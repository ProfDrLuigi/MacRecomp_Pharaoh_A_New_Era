using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using Mono.Cecil;
using Mono.Cecil.Cil;

static class InjectModBootstrap
{
    static int Main(string[] args)
    {
        if (args.Length != 3) return 2;
        string digest = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(args[0]))).ToLowerInvariant();
        if (digest != "92c2dcda62e175b7ab9a4431b7fb5b5d48b14bda9c9d21a307b3f1f6066b9e53")
            throw new InvalidOperationException("Unexpected native managed assembly");
        using var resolver = new DefaultAssemblyResolver();
        resolver.AddSearchDirectory(Path.GetDirectoryName(Path.GetFullPath(args[0])));
        using var module = ModuleDefinition.ReadModule(args[0], new ReaderParameters { AssemblyResolver = resolver, InMemory = true });
        using var bootstrap = ModuleDefinition.ReadModule(args[1]);
        var entry = module.GetType("CoreSceneManager").Methods.Single(method =>
            method.Name == "Awake" && !method.HasParameters && method.ReturnType.FullName == "System.Void");
        if (!entry.Body.Instructions.Any(instruction => instruction.Operand is MethodReference method &&
                method.Name == "GameStart" && method.DeclaringType.FullName == "CoreSceneManager"))
            throw new InvalidOperationException("Unexpected core scene lifecycle");
        var start = bootstrap.GetType("PharaohModBootstrap").Methods.Single(method => method.Name == "Start");
        entry.Body.GetILProcessor().InsertBefore(entry.Body.Instructions[0],
            Instruction.Create(OpCodes.Call, module.ImportReference(start)));
        module.Write(args[2]);
        return 0;
    }
}
