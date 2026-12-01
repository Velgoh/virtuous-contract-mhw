using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using SharpPluginLoader.Core;

namespace SimpleQuestCompleteSPL;

/// <summary>
/// Collision-free SharpPluginLoader replacement for SimpleQuestComplete.dll.
/// Uses SPL lifecycle events instead of hooking Quest:EnterQuest / Main:Update.
/// </summary>
public unsafe class Plugin : IPlugin
{
    public string Name => "SimpleQuestCompleteSPL";
    public string Author => "Custom";

    private const int VkHome = 0x24;
    private const long CooldownMs = 750;
    private const int ProtectedQuestId = 505; // Across the Lost Path

    private bool _inQuest;
    private int _enteredQuestId;
    private bool _homeWasDown;
    private bool _waitingForRelease;
    private long _lastTriggerTicks;
    private nint _endQuestAddr;

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int vKey);

    public PluginData Initialize() => new PluginData();

    public void OnLoad()
    {
        _endQuestAddr = ResolveEndQuestAddress();
        Log.Info($"[SimpleQuestCompleteSPL] Ready (EndQuest=0x{_endQuestAddr:X}; 0 extra native hooks).");
    }

    private static nint ResolveEndQuestAddress()
    {
        try
        {
            var repo = typeof(Quest).Assembly.GetType("SharpPluginLoader.Core.Memory.AddressRepository");
            var getMethod = repo?.GetMethod("Get", BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static);
            if (getMethod?.Invoke(null, ["Quest:EndQuest"]) is nint addr && addr != 0)
            {
                return addr;
            }
        }
        catch
        {
            // Fall back to verified 15.23.00 RVA below.
        }

        using var proc = Process.GetCurrentProcess();
        var main = proc.MainModule;
        return main != null ? main.BaseAddress + 0x01B65490 : 0;
    }

    public void OnQuestEnter(int questId)
    {
        _inQuest = true;
        _enteredQuestId = questId;
        _waitingForRelease = (GetAsyncKeyState(VkHome) & 0x8000) != 0;
        _homeWasDown = _waitingForRelease;
    }

    public void OnQuestLeave(int questId) => ResetQuestState();
    public void OnQuestComplete(int questId) => ResetQuestState();
    public void OnQuestFail(int questId) => ResetQuestState();
    public void OnQuestReturn(int questId) => ResetQuestState();
    public void OnQuestAbandon(int questId) => ResetQuestState();

    public void OnUpdate(float deltaTime)
    {
        var down = (GetAsyncKeyState(VkHome) & 0x8000) != 0;
        if (!down)
        {
            _waitingForRelease = false;
            _homeWasDown = false;
            return;
        }

        var edge = !_homeWasDown;
        _homeWasDown = true;
        if (_waitingForRelease || !edge)
        {
            return;
        }

        var nowTicks = Stopwatch.GetTimestamp();
        if (_lastTriggerTicks != 0 && (nowTicks - _lastTriggerTicks) * 1000 / Stopwatch.Frequency < CooldownMs)
        {
            return;
        }

        HandleHomePressed(nowTicks);
    }

    private void ResetQuestState()
    {
        _inQuest = false;
        _enteredQuestId = 0;
        _waitingForRelease = false;
    }

    private void HandleHomePressed(long nowTicks)
    {
        try
        {
            var quest = Quest.SingletonInstance;
            if (quest == null || quest.Instance == 0)
            {
                return;
            }

            ref var endTimer = ref Quest.QuestEndTimer;
            if (endTimer.Active && !endTimer.Ended())
            {
                endTimer.SetToEnd();
                _lastTriggerTicks = nowTicks;
                Log.Info("[SimpleQuestCompleteSPL] Return timer skipped via Home.");
                return;
            }

            var qid = Quest.CurrentQuestId;
            if (!_inQuest || qid <= 0 || qid != _enteredQuestId)
            {
                return;
            }

            if (qid == ProtectedQuestId)
            {
                Log.Info($"[SimpleQuestCompleteSPL] Home ignored for protected progression quest {qid}.");
                return;
            }

            if (Quest.QuestState != 2)
            {
                return;
            }

            if (_endQuestAddr == 0)
            {
                _endQuestAddr = ResolveEndQuestAddress();
            }
            if (_endQuestAddr == 0)
            {
                Log.Warn("[SimpleQuestCompleteSPL] Quest:EndQuest address not resolved.");
                return;
            }

            var objectives = Quest.Objectives;
            var savedCounts = new short[objectives.Length];
            for (var i = 0; i < objectives.Length; i++)
            {
                savedCounts[i] = objectives[i].Count;
                if (objectives[i].RequiredCount > 0 && objectives[i].Count < objectives[i].RequiredCount)
                {
                    objectives[i].Count = objectives[i].RequiredCount;
                }
            }

            var beforeState = Quest.QuestState;
            ((delegate* unmanaged[Cdecl]<nint, byte, uint, uint, void>)_endQuestAddr)(quest.Instance, 1, 0, 3);
            _lastTriggerTicks = nowTicks;

            if (Quest.QuestState == beforeState)
            {
                for (var i = 0; i < objectives.Length; i++)
                {
                    objectives[i].Count = savedCounts[i];
                }
                Log.Info($"[SimpleQuestCompleteSPL] Quest {qid} EndQuest not accepted; restored objective counts.");
            }
            else
            {
                Log.Info($"[SimpleQuestCompleteSPL] Completed quest {qid} via Home.");
            }
        }
        catch (Exception ex)
        {
            Log.Error($"[SimpleQuestCompleteSPL] Error on Home action: {ex.Message}");
        }
    }
}
