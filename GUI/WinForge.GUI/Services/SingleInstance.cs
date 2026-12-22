/*
 * Copyright 2026 Julien Bombled
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

using System.Runtime.InteropServices;
using System.Security.Principal;

namespace WinForge.GUI.Services;

/// <summary>
/// The lock that keeps one instance per user session.
/// </summary>
public interface ISingleInstanceLock : IDisposable
{
    /// <summary>
    /// Takes the lock, waiting at most the given time for its holder to release it.
    /// </summary>
    bool TryAcquire(TimeSpan wait);

    /// <summary>
    /// Asks the instance holding the lock to show its window.
    /// </summary>
    void SignalHolder();

    /// <summary>
    /// Calls <paramref name="activate"/> whenever another instance asks for the window.
    /// </summary>
    void ListenForActivation(Action activate);
}

/// <summary>
/// Decides at startup whether this process runs or hands over to the first one.
/// </summary>
public static class SingleInstanceStartup
{
    /// <summary>
    /// Argument of a process started by "Restart now": it waits for the old one to exit.
    /// </summary>
    public const string RestartArgument = "--restart";

    /// <summary>
    /// Longest wait of a restarted process for the old one.
    /// </summary>
    public static readonly TimeSpan RestartWaitTimeout = TimeSpan.FromSeconds(30);

    public static bool TryEnter(ISingleInstanceLock instanceLock, IReadOnlyCollection<string> arguments)
    {
        ArgumentNullException.ThrowIfNull(instanceLock);
        ArgumentNullException.ThrowIfNull(arguments);

        TimeSpan wait = arguments.Contains(RestartArgument, StringComparer.OrdinalIgnoreCase)
            ? RestartWaitTimeout
            : TimeSpan.Zero;
        if (instanceLock.TryAcquire(wait))
        {
            return true;
        }

        instanceLock.SignalHolder();
        return false;
    }
}

/// <summary>
/// Named mutex and event in the session namespace. Acquire and dispose on the same thread.
/// </summary>
public sealed class SingleInstanceLock : ISingleInstanceLock
{
    private const string NamePrefix = @"Local\WinForge.GUI";
    private const int AnyProcess = -1;

    private readonly string _mutexName;
    private readonly string _eventName;
    private Mutex? _mutex;
    private EventWaitHandle? _activation;
    private RegisteredWaitHandle? _registration;
    private bool _owned;

    /// <summary>
    /// Elevated and standard processes use distinct names: Windows would let neither
    /// open nor bring forward the other one, so they must not block each other.
    /// </summary>
    public SingleInstanceLock()
        : this(NamePrefix + (IsElevated() ? ".Elevated" : ".Standard"))
    {
    }

    internal SingleInstanceLock(string name)
    {
        _mutexName = name + ".Lock";
        _eventName = name + ".Activate";
    }

    public bool TryAcquire(TimeSpan wait)
    {
        _mutex ??= new Mutex(initiallyOwned: false, _mutexName);
        try
        {
            _owned = _mutex.WaitOne(wait);
        }
        catch (AbandonedMutexException)
        {
            // The previous holder died without releasing: the lock is ours
            _owned = true;
        }

        if (_owned)
        {
            _activation = new EventWaitHandle(false, EventResetMode.AutoReset, _eventName);
        }

        return _owned;
    }

    public void SignalHolder()
    {
        // This process was just started by the user, so it may pass the foreground right on
        _ = AllowSetForegroundWindow(AnyProcess);
        using EventWaitHandle activation = new EventWaitHandle(false, EventResetMode.AutoReset, _eventName);
        activation.Set();
    }

    public void ListenForActivation(Action activate)
    {
        ArgumentNullException.ThrowIfNull(activate);
        if (_activation is null)
        {
            return;
        }

        _registration = ThreadPool.RegisterWaitForSingleObject(
            _activation, (_, _) => activate(), null, Timeout.Infinite, executeOnlyOnce: false);
    }

    public void Dispose()
    {
        _registration?.Unregister(null);
        _registration = null;
        _activation?.Dispose();
        _activation = null;
        if (_owned)
        {
            _mutex?.ReleaseMutex();
            _owned = false;
        }

        _mutex?.Dispose();
        _mutex = null;
    }

    private static bool IsElevated()
    {
        using WindowsIdentity identity = WindowsIdentity.GetCurrent();
        return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AllowSetForegroundWindow(int processId);
}
