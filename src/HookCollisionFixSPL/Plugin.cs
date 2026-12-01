using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using SharpPluginLoader.Core;

namespace HookCollisionFixSPL;

/// <summary>
/// Repairs MinHook trampolines whose continuation target falls inside
/// SharpPluginLoader's 7-byte Reloaded.Hooks prologue overwrite.
/// Runs once at OnLoad and once after OnUpdate+3s with zero native hooks.
/// </summary>
public unsafe class Plugin : IPlugin
{
    public string Name => "HookCollisionFixSPL";
    public string Author => "Custom";

    private const uint MemCommit = 0x1000;
    private const uint MemReserve = 0x2000;
    private const uint MemPrivate = 0x20000;
    private const uint PageExecute = 0x10;
    private const uint PageExecuteRead = 0x20;
    private const uint PageExecuteReadWrite = 0x40;
    private const uint PageExecuteWriteCopy = 0x80;
    private const uint PageGuard = 0x100;

    private bool _done;
    private float _elapsed;
    private nint _stubPage;
    private int _stubOffset;

    [StructLayout(LayoutKind.Sequential)]
    private struct MemoryBasicInformation
    {
        public nint BaseAddress;
        public nint AllocationBase;
        public uint AllocationProtect;
        public ushort PartitionId;
        public nuint RegionSize;
        public uint State;
        public uint Protect;
        public uint Type;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern nuint VirtualQuery(nint lpAddress, out MemoryBasicInformation lpBuffer, nuint dwLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern nint VirtualAlloc(nint lpAddress, nuint dwSize, uint flAllocationType, uint flProtect);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualProtect(nint lpAddress, nuint dwSize, uint flNewProtect, out uint lpflOldProtect);

    [DllImport("kernel32.dll")]
    private static extern nint GetCurrentProcess();

    [DllImport("kernel32.dll")]
    private static extern bool FlushInstructionCache(nint hProcess, nint lpBaseAddress, nuint dwSize);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern nint GetModuleHandleW(string lpModuleName);

    private readonly record struct TargetSpec(
        string Name,
        nint FallbackRva,
        byte[] ExpectedPost7,
        byte[] OrigFirst5,
        byte[] Orig5ToResume,
        int ResumeOffset);

    private static readonly TargetSpec[] Targets =
    [
        new TargetSpec(
            "Monster:Dtor",
            0x01CA47E0,
            [0x90, 0x90, 0x90, 0x48, 0x89, 0x74, 0x24, 0x18],
            [0x48, 0x89, 0x5C, 0x24, 0x08],
            [0x48, 0x89, 0x6C, 0x24, 0x10],
            10),
        new TargetSpec(
            "Monster:Ctor",
            0x01CA1F00,
            [0x90, 0x90, 0x48, 0x89, 0x4C, 0x24, 0x08],
            [0x44, 0x89, 0x44, 0x24, 0x18],
            [0x89, 0x54, 0x24, 0x10],
            9),
    ];

    public PluginData Initialize() => new PluginData();

    public void OnLoad()
    {
        RepairCollisions("OnLoad");
    }

    public void OnUpdate(float deltaTime)
    {
        if (_done)
        {
            return;
        }

        _elapsed += deltaTime > 0 ? deltaTime : 0.016f;
        if (_elapsed < 3.0f)
        {
            return;
        }

        _done = true;
        RepairCollisions("OnUpdate+3s");
    }

    private void RepairCollisions(string stage)
    {
        try
        {
            using var proc = Process.GetCurrentProcess();
            var mainBase = proc.MainModule?.BaseAddress ?? 0x140000000;
            if (mainBase == 0)
            {
                Log.Warn($"[HookCollisionFixSPL] ({stage}) Could not resolve main module base.");
                return;
            }

            var resolved = new List<(TargetSpec Spec, long TargetAddr)>();
            foreach (var spec in Targets)
            {
                var addr = ResolveAddress(spec.Name, mainBase, spec.FallbackRva);
                if (addr == 0 || !IsTargetMatch((byte*)addr, spec.ExpectedPost7))
                {
                    continue;
                }

                resolved.Add((spec, addr));
            }

            if (resolved.Count == 0)
            {
                Log.Info($"[HookCollisionFixSPL] ({stage}) No active Reloaded.Hooks collision targets matched.");
                return;
            }

            var patchCount = 0;
            long scanAddr = Math.Max(0x10000L, mainBase - 0x80000000L);
            long scanEnd = mainBase + 0x80000000L;

            while (scanAddr < scanEnd)
            {
                if (VirtualQuery((nint)scanAddr, out var mbi, (nuint)sizeof(MemoryBasicInformation)) == 0)
                {
                    break;
                }

                long regionBase = mbi.BaseAddress;
                long regionSize = (long)mbi.RegionSize;
                if (regionSize <= 0)
                {
                    break;
                }

                if (mbi.State == MemCommit && mbi.Type == MemPrivate && IsExecutableProtect(mbi.Protect) && regionSize <= 0x200000)
                {
                    var p = (byte*)regionBase;
                    for (long i = 5; i <= regionSize - 5; i++)
                    {
                        if (p[i] != 0xE9)
                        {
                            continue;
                        }

                        long e9Addr = regionBase + i;
                        int rel = *(int*)(p + i + 1);
                        long dest = e9Addr + 5 + rel;

                        foreach (var (spec, targetAddr) in resolved)
                        {
                            if (dest != targetAddr + 5 || !BytesEqual(p + i - 5, spec.OrigFirst5))
                            {
                                continue;
                            }

                            var stubAddr = CreateContinuationStub(e9Addr, spec.Orig5ToResume, targetAddr + spec.ResumeOffset);
                            if (stubAddr == 0)
                            {
                                Log.Error($"[HookCollisionFixSPL] ({stage}) Failed to allocate stub near 0x{e9Addr:X} for {spec.Name}.");
                                continue;
                            }

                            long newRelLong = stubAddr - (e9Addr + 5);
                            if (newRelLong < int.MinValue || newRelLong > int.MaxValue)
                            {
                                Log.Error($"[HookCollisionFixSPL] ({stage}) Stub 0x{stubAddr:X} out of rel32 range for 0x{e9Addr:X}.");
                                continue;
                            }

                            if (!VirtualProtect((nint)e9Addr, 5, PageExecuteReadWrite, out var oldProt))
                            {
                                Log.Error($"[HookCollisionFixSPL] ({stage}) VirtualProtect failed at 0x{e9Addr:X} (err={Marshal.GetLastWin32Error()}).");
                                continue;
                            }

                            *(int*)(e9Addr + 1) = (int)newRelLong;
                            VirtualProtect((nint)e9Addr, 5, oldProt, out _);
                            FlushInstructionCache(GetCurrentProcess(), (nint)e9Addr, 5);

                            patchCount++;
                            Log.Info($"[HookCollisionFixSPL] Patched {spec.Name} trampoline at 0x{e9Addr:X}: 0x{dest:X} -> stub 0x{stubAddr:X} -> 0x{targetAddr + spec.ResumeOffset:X}");
                        }
                    }
                }

                long next = regionBase + regionSize;
                if (next <= scanAddr)
                {
                    break;
                }
                scanAddr = next;
            }

            if (patchCount == 0)
            {
                Log.Info($"[HookCollisionFixSPL] ({stage}) Verified Monster:Dtor & Monster:Ctor trampolines clean (0 collisions).");
            }

            LogLuaEngineDtorTrampoline(stage);
        }
        catch (Exception ex)
        {
            Log.Error($"[HookCollisionFixSPL] ({stage}) Error: {ex.Message}");
        }
    }

    private static void LogLuaEngineDtorTrampoline(string stage)
    {
        nint luaBase = GetModuleHandleW("LuaEngine.dll");
        if (luaBase == 0)
        {
            return;
        }

        nint ptrSlot = luaBase + 0x18D030;
        if (VirtualQuery(ptrSlot, out var slotMbi, (nuint)sizeof(MemoryBasicInformation)) == 0 || slotMbi.State != MemCommit)
        {
            return;
        }

        long origFn = *(long*)ptrSlot;
        if (origFn == 0 || VirtualQuery((nint)origFn, out var trampMbi, (nuint)sizeof(MemoryBasicInformation)) == 0
            || trampMbi.State != MemCommit || !IsExecutableProtect(trampMbi.Protect))
        {
            return;
        }

        var t = (byte*)origFn;
        if (t[0] == 0x48 && t[1] == 0x89 && t[2] == 0x5C && t[3] == 0x24 && t[4] == 0x08 && t[5] == 0xE9)
        {
            long dest = origFn + 10 + *(int*)(origFn + 6);
            Log.Info($"[HookCollisionFixSPL] ({stage}) LuaEngine Monster:Dtor trampoline 0x{origFn:X} -> 0x{dest:X}");
        }
    }

    private long CreateContinuationStub(long nearAddr, byte[] orig5ToResume, long resumeAddr)
    {
        int stubLen = orig5ToResume.Length + 14;
        if (_stubPage == 0 || _stubOffset + stubLen > 0x1000 || Math.Abs((long)_stubPage + _stubOffset - (nearAddr + 5)) > int.MaxValue - 0x1000)
        {
            nint page = 0;
            long candidate = (nearAddr & ~0xFFFFL) - 0x10000;
            for (int attempt = 0; attempt < 4096 && candidate > 0x10000; attempt++, candidate -= 0x10000)
            {
                if (Math.Abs(candidate - (nearAddr + 5)) > int.MaxValue - 0x1000)
                {
                    break;
                }

                page = VirtualAlloc((nint)candidate, 0x1000, MemCommit | MemReserve, PageExecuteReadWrite);
                if (page != 0)
                {
                    break;
                }
            }

            if (page == 0)
            {
                candidate = (nearAddr & ~0xFFFFL) + 0x10000;
                for (int attempt = 0; attempt < 4096; attempt++, candidate += 0x10000)
                {
                    if (Math.Abs(candidate - (nearAddr + 5)) > int.MaxValue - 0x1000)
                    {
                        break;
                    }

                    page = VirtualAlloc((nint)candidate, 0x1000, MemCommit | MemReserve, PageExecuteReadWrite);
                    if (page != 0)
                    {
                        break;
                    }
                }
            }

            if (page == 0)
            {
                return 0;
            }

            _stubPage = page;
            _stubOffset = 0;
        }

        long stubAddr = (long)_stubPage + _stubOffset;
        var dst = (byte*)stubAddr;
        for (int i = 0; i < orig5ToResume.Length; i++)
        {
            dst[i] = orig5ToResume[i];
        }

        int j = orig5ToResume.Length;
        dst[j + 0] = 0xFF;
        dst[j + 1] = 0x25;
        dst[j + 2] = 0x00;
        dst[j + 3] = 0x00;
        dst[j + 4] = 0x00;
        dst[j + 5] = 0x00;
        *(ulong*)(dst + j + 6) = (ulong)resumeAddr;

        FlushInstructionCache(GetCurrentProcess(), (nint)stubAddr, 32);
        _stubOffset = (_stubOffset + stubLen + 15) & ~15;
        return stubAddr;
    }

    private static long ResolveAddress(string name, long mainBase, nint fallbackRva)
    {
        try
        {
            var repo = typeof(Quest).Assembly.GetType("SharpPluginLoader.Core.Memory.AddressRepository");
            var getMethod = repo?.GetMethod("Get", BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static);
            if (getMethod?.Invoke(null, [name]) is nint addr && addr != 0)
            {
                return addr;
            }
        }
        catch
        {
            // Fall back to verified 15.23.00 RVA below.
        }

        return mainBase + fallbackRva;
    }

    private static bool IsTargetMatch(byte* ptr, byte[] expectedPost7)
    {
        if (ptr[0] != 0xFF || ptr[1] != 0x24 || ptr[2] != 0x25)
        {
            return false;
        }

        return BytesEqual(ptr + 7, expectedPost7);
    }

    private static bool BytesEqual(byte* ptr, byte[] expected)
    {
        for (int i = 0; i < expected.Length; i++)
        {
            if (ptr[i] != expected[i])
            {
                return false;
            }
        }
        return true;
    }

    private static bool IsExecutableProtect(uint protect)
    {
        if ((protect & PageGuard) != 0)
        {
            return false;
        }

        uint baseProt = protect & 0xFF;
        return baseProt is PageExecute or PageExecuteRead or PageExecuteReadWrite or PageExecuteWriteCopy;
    }
}
