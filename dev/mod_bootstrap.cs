using System;
using System.IO;
using System.Reflection;
using UnityEngine;

// Called on Unity's main thread before the core scene starts.
public static class PharaohModBootstrap
{
    private static bool started;

    public static void Start()
    {
        if (started || Environment.GetEnvironmentVariable("PCNATIVE_MODS_ENABLED") != "1")
            return;
        started = true;
        try
        {
            string executable = Path.Combine(Path.GetDirectoryName(Application.dataPath), "Pharaoh.exe");
            string root = Path.Combine(Path.GetDirectoryName(executable), "BepInEx");
            Debug.Log("[PCNative Mods] Loading BepInEx from " + root);
            string core = Path.Combine(root, "core");
            string plugins = Path.Combine(root, "plugins");
            AppDomain.CurrentDomain.AssemblyResolve += delegate(object sender, ResolveEventArgs args)
            {
                string name = new AssemblyName(args.Name).Name + ".dll";
                string candidate = Path.Combine(core, name);
                if (File.Exists(candidate)) return Assembly.LoadFrom(candidate);
                candidate = Path.Combine(plugins, name);
                return File.Exists(candidate) ? Assembly.LoadFrom(candidate) : null;
            };
            Assembly bepin = Assembly.LoadFrom(Path.Combine(core, "BepInEx.dll"));
            Debug.Log("[PCNative Mods] Core loaded.");
            Type paths = bepin.GetType("BepInEx.Paths", true);
            MethodInfo setPath = paths.GetMethod("SetExecutablePath", BindingFlags.Static | BindingFlags.NonPublic);
            string managed = Path.Combine(Path.GetDirectoryName(executable), "Pharaoh_Data", "Managed");
            Debug.Log("[PCNative Mods] Configuring paths.");
            setPath.Invoke(null, new object[] { executable, root, managed, new string[] { core, plugins } });
            Type chainloader = bepin.GetType("BepInEx.Bootstrap.Chainloader", true);
            Debug.Log("[PCNative Mods] Initializing chainloader.");
            chainloader.GetMethod("Initialize").Invoke(null, new object[] { null, false, null });
            Debug.Log("[PCNative Mods] Starting chainloader.");
            chainloader.GetMethod("Start").Invoke(null, null);
            Debug.Log("[PCNative Mods] BepInEx chainloader returned.");
        }
        catch (Exception error)
        {
            Debug.LogError("[PCNative Mods] " + error);
        }
    }
}
