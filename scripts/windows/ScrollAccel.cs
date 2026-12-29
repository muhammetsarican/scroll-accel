// scroll-accel for Windows: mouse wheel acceleration using a low-level mouse hook.
// Written for C# 5, so the compiler that ships with Windows can build it.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

public class Config
{
    public double MaxMult = 20, Slowness = 3.5, BuildGap = 0.15, HoldGap = 0.6, ResetTimeout = 1.5;
    public double[] Curve = { 1, 1, 1, 1, 1.25, 1.5, 1.75, 2, 2.3, 2.6, 3, 3.5, 4, 4.5, 5, 7, 10, 15, 20 };

    public static Config Load(string path)
    {
        Config c = new Config();
        string[] lines;
        try { lines = File.ReadAllLines(path); }
        catch (IOException) { return c; }
        catch (UnauthorizedAccessException) { return c; }

        foreach (string line in lines)
        {
            string[] kv = line.Split('#')[0].Split(new[] { '=' }, 2);
            if (kv.Length != 2) continue;
            string key = kv[0].Trim();
            double[] v = Parse(kv[1]);
            if (v == null) continue;             // Invalid value: keep the default
            if (key == "CURVE") { if (v[0] >= 1 && IsSorted(v)) c.Curve = v; continue; }
            if (v.Length != 1) continue;
            switch (key)
            {
                case "MAX_MULT": c.MaxMult = v[0]; break;
                case "SLOWNESS": c.Slowness = v[0]; break;
                case "BUILD_GAP": c.BuildGap = v[0]; break;
                case "HOLD_GAP": c.HoldGap = v[0]; break;
                case "RESET_TIMEOUT": c.ResetTimeout = v[0]; break;
            }
        }
        if (!(c.BuildGap <= c.HoldGap && c.HoldGap < c.ResetTimeout))
        {
            Config d = new Config();
            c.BuildGap = d.BuildGap; c.HoldGap = d.HoldGap; c.ResetTimeout = d.ResetTimeout;
        }
        return c;
    }

    static double[] Parse(string text)
    {
        string[] parts = text.Split(',');
        double[] v = new double[parts.Length];
        for (int i = 0; i < parts.Length; i++)
            // InvariantCulture: "3.5" must work on systems that use a decimal comma
            if (!double.TryParse(parts[i], NumberStyles.Float, CultureInfo.InvariantCulture, out v[i])
                || !(v[i] > 0 && v[i] < 1000)) return null;
        return v;
    }

    static bool IsSorted(double[] v)
    {
        for (int i = 1; i < v.Length; i++) if (v[i] < v[i - 1]) return false;
        return true;
    }
}

// Same logic as the Linux version. level = (fractional) position on the speed curve.
public class Accelerator
{
    const int SlowGrace = 2;        // Slow ticks in a row allowed before losing speed
    const double SlowDecay = 0.6;   // Curve position is multiplied by this on each later slow tick

    readonly Config cfg;
    readonly double[] curve;
    double lastTime = double.NegativeInfinity, level, carry;
    int direction, slow;

    public Accelerator(Config config)
    {
        cfg = config;
        curve = BuildCurve(config.Curve, Math.Max(1, config.MaxMult));
    }

    // Cuts the curve at max, or extends it by its last growth ratio if max is higher
    static double[] BuildCurve(double[] source, double max)
    {
        List<double> r = new List<double>();
        foreach (double v in source) if (v < max) r.Add(v);
        if (r.Count == source.Length)
        {
            int n = source.Length;
            double ratio = n > 1 ? Math.Max(1.1, source[n - 1] / source[n - 2]) : 1.1;
            while (r[r.Count - 1] * ratio < max) r.Add(r[r.Count - 1] * ratio);
        }
        r.Add(max);
        return r.ToArray();
    }

    double Multiplier()
    {
        int i = (int)level;
        if (i >= curve.Length - 1) return curve[curve.Length - 1];
        return curve[i] + (curve[i + 1] - curve[i]) * (level - i);
    }

    // Takes real wheel ticks (signed) and a time in seconds, returns the extra ticks to send
    public int Tick(int value, double t)
    {
        int dir = Math.Sign(value);
        double gap = t - lastTime;
        lastTime = t;

        if (dir != direction || !(gap >= 0 && gap < cfg.ResetTimeout))
        {
            direction = dir; level = 0; carry = 0; slow = 0;
            return 0;
        }
        if (gap <= cfg.BuildGap)
        {
            slow = 0;
            level = Math.Min(curve.Length - 1, level + 1 / cfg.Slowness);
        }
        else
        {
            slow++;
            if (slow > SlowGrace) level *= SlowDecay;
            if (gap > cfg.HoldGap) level *= (cfg.ResetTimeout - gap) / (cfg.ResetTimeout - cfg.HoldGap);
            if (level < 1) { level = 0; carry = 0; }
        }
        carry += (Multiplier() - 1) * Math.Abs(value);
        int extra = (int)carry;
        carry -= extra;
        return dir * extra;
    }
}

public static class Program
{
    const int WH_MOUSE_LL = 14, WM_MOUSEWHEEL = 0x020A, WM_SEND_EXTRA = 0x8001;
    const int WHEEL_DELTA = 120, LLMHF_INJECTED = 1, MOUSEEVENTF_WHEEL = 0x0800;
    const int MaxTicksPerEvent = 272;   // The wheel delta is a signed 16-bit number: 272 * 120 < 32768

    [StructLayout(LayoutKind.Sequential)]
    struct MouseHookData { public int X, Y; public uint MouseData, Flags, Time; public IntPtr ExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    struct MouseInput { public int X, Y, MouseData; public uint Flags, Time; public IntPtr ExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    struct Input { public uint Type; public MouseInput Mouse; }
    [StructLayout(LayoutKind.Sequential)]
    struct Message { public IntPtr Hwnd; public uint Id; public IntPtr WParam, LParam; public uint Time; public int X, Y; }

    delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint thread);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern int GetMessage(out Message msg, IntPtr hwnd, uint min, uint max);
    [DllImport("user32.dll")] static extern bool PostThreadMessage(uint thread, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint SendInput(uint count, Input[] inputs, int size);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);

    static readonly Stopwatch Clock = Stopwatch.StartNew();
    static readonly HookProc Callback = OnMouse;   // Static, so the GC can't collect it while hooked
    static Accelerator accel;
    static uint mainThread;

    static IntPtr OnMouse(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0 && (int)wParam == WM_MOUSEWHEEL)
        {
            MouseHookData e = (MouseHookData)Marshal.PtrToStructure(lParam, typeof(MouseHookData));
            int delta = (short)(e.MouseData >> 16);
            // Skip our own ticks, and the fine-grained deltas of touchpads
            if ((e.Flags & LLMHF_INJECTED) == 0 && delta != 0 && delta % WHEEL_DELTA == 0)
            {
                int extra = accel.Tick(delta / WHEEL_DELTA, Clock.Elapsed.TotalSeconds);
                // Send from the message loop: the hook must return quickly
                if (extra != 0) PostThreadMessage(mainThread, WM_SEND_EXTRA, (IntPtr)extra, IntPtr.Zero);
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
    }

    static void SendTicks(int ticks)
    {
        List<Input> inputs = new List<Input>();
        while (ticks != 0)
        {
            int part = Math.Max(-MaxTicksPerEvent, Math.Min(MaxTicksPerEvent, ticks));
            Input input = new Input();             // Type 0 = mouse
            input.Mouse.Flags = MOUSEEVENTF_WHEEL;
            input.Mouse.MouseData = part * WHEEL_DELTA;
            inputs.Add(input);
            ticks -= part;
        }
        SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf(typeof(Input)));
    }

    public static int Main(string[] args)
    {
        bool first;
        using (Mutex mutex = new Mutex(true, "Local\\scroll-accel", out first))
        {
            if (!first) return 0;
            string dir = AppDomain.CurrentDomain.BaseDirectory;
            accel = new Accelerator(Config.Load(Path.Combine(dir, "scroll-accel.conf")));
            mainThread = GetCurrentThreadId();

            IntPtr hook = SetWindowsHookEx(WH_MOUSE_LL, Callback, GetModuleHandle(null), 0);
            if (hook == IntPtr.Zero) return 1;
            Message msg;
            while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0)
                if (msg.Id == WM_SEND_EXTRA) SendTicks((int)msg.WParam);
            UnhookWindowsHookEx(hook);
            return 0;
        }
    }
}
