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

namespace WinForge.GUI.UITests;

/// <summary>
/// Real keyboard input through SendInput: what a user's keys do, not a UI Automation call.
/// </summary>
internal static class KeyboardInput
{
    public const ushort Tab = 0x09;
    public const ushort Control = 0x11;
    public const ushort Digit1 = 0x31;
    public const ushort F1 = 0x70;

    private const uint InputKeyboard = 1;
    private const uint KeyUp = 0x0002;

    /// <summary>Holds the keys down in order, then releases them in reverse order.</summary>
    public static void Press(int processId, IntPtr window, params ushort[] virtualKeys)
    {
        BringToFront(processId, window);

        Input[] inputs = virtualKeys.Select(key => Key(key, 0))
            .Concat(virtualKeys.Reverse().Select(key => Key(key, KeyUp)))
            .ToArray();
        uint sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Input>());
        if (sent != inputs.Length)
        {
            throw new InvalidOperationException($"SendInput sent {sent} of {inputs.Length} events (error {Marshal.GetLastWin32Error()}).");
        }
    }

    // Keys go to the window in front: sending them elsewhere would make the test meaningless
    private static void BringToFront(int processId, IntPtr window)
    {
        if (!IsInFront(processId))
        {
            uint foregroundThread = GetWindowThreadProcessId(GetForegroundWindow(), out _);
            uint currentThread = GetCurrentThreadId();
            AttachThreadInput(currentThread, foregroundThread, true);
            SetForegroundWindow(window);
            AttachThreadInput(currentThread, foregroundThread, false);
            Thread.Sleep(200);
        }

        if (!IsInFront(processId))
        {
            throw new InvalidOperationException("The application window is not in front: the keys were not sent.");
        }
    }

    private static bool IsInFront(int processId)
    {
        GetWindowThreadProcessId(GetForegroundWindow(), out uint owner);
        return owner == processId;
    }

    private static Input Key(ushort virtualKey, uint flags) => new()
    {
        Type = InputKeyboard,
        Data = new InputUnion { Keyboard = new KeyboardData { VirtualKey = virtualKey, Flags = flags } }
    };

    [StructLayout(LayoutKind.Sequential)]
    private struct Input
    {
        public uint Type;
        public InputUnion Data;
    }

    // The mouse member gives the union its native size
    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion
    {
        [FieldOffset(0)] public MouseData Mouse;
        [FieldOffset(0)] public KeyboardData Keyboard;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MouseData
    {
        public int X;
        public int Y;
        public uint Data;
        public uint Flags;
        public uint Time;
        public IntPtr ExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyboardData
    {
        public ushort VirtualKey;
        public ushort ScanCode;
        public uint Flags;
        public uint Time;
        public IntPtr ExtraInfo;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint count, Input[] inputs, int size);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    [DllImport("user32.dll")]
    private static extern bool AttachThreadInput(uint attach, uint attachTo, bool value);

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();
}
