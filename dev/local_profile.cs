// Local filesystem, unavailable-video, and graphics options compatibility for the pinned Pharaoh 1.5 Steam build.
// Steam initialization, identity, authorization and achievement APIs are unchanged.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using Mono.Cecil;
using Mono.Cecil.Cil;

static class LocalProfile
{
    const string SteamAssembly = "Facepunch.Steamworks.Win64.dll";
    const string GameAssembly = "Assembly-CSharp.dll";
    const string StorageType = "SerializationSettings";
    const string HelperName = "GetLocalProfileDirectoryName";

    record Site(string Type, string Method, int Offset, int Local);
    static readonly Site[] Sites = {
        new("ABaseLevelManager", "OnButtonLoadClickCallback", 0x0044, 7),
        new("ABaseLevelManager", "OnButtonSavelickCallback", 0x007d, 7),
        new("FileManager", "ScanForUserMaps", 0x0005, 0),
        new("FileManager", "GetUserMapPath", 0x0005, 0),
        new("FileManager", "DeleteUserMapByName", 0x0005, 1),
        new("InGameCreateSave", "CheckSaveNameValidity", 0x0038, 4),
        new("MenuLevelEditorPanel", "InUnityLoad", 0x001c, 5),
        new("OptionManager", "GetConfigPath", 0x0005, 0),
        new(StorageType, "get_FamilyFolder", 0x0005, 0),
        new(StorageType, "get_UserMapFolder", 0x0005, 0),
        new("CustomMapsSource", "GetPath", 0x000d, 0),
        new("Achievements.AchievementsService", "get_FolderPath", 0x0005, 0),
        new("I2.Loc.I2BasePersistentStorage", "UpdateFilename", 0x001b, 0),
    };

    record Rewrite(MethodDefinition Method, int Index);
    record MethodSnapshot(string Header, string[] Locals, string[] Handlers, string[] Instructions);

    static void Check(bool ok, string detail)
    {
        if (!ok) throw new InvalidDataException(detail);
    }

    static string Hash(string path)
    {
        using var stream = File.OpenRead(path);
        return Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
    }

    static void VerifyInput(string path, JsonElement pins)
    {
        string key = "Pharaoh_Data/Managed/" + Path.GetFileName(path);
        string expected = pins.GetProperty(key).GetString()!;
        Check(Hash(path) == expected, "Input hash mismatch: " + path);
    }

    static IEnumerable<TypeDefinition> Descendants(TypeDefinition type)
    {
        yield return type;
        foreach (var nested in type.NestedTypes)
            foreach (var entry in Descendants(nested))
                yield return entry;
    }

    static IEnumerable<TypeDefinition> Types(ModuleDefinition module) =>
        module.Types.SelectMany(Descendants);

    static IEnumerable<MethodDefinition> Methods(ModuleDefinition module) =>
        Types(module).SelectMany(type => type.Methods);

    static bool IsSteamIdGetter(MethodReference method) =>
        method.DeclaringType.FullName == "Steamworks.SteamClient" &&
        method.Name == "get_SteamId" &&
        method.ReturnType.FullName == "Steamworks.SteamId" &&
        !method.HasThis && method.Parameters.Count == 0;

    static int LocalIndex(Instruction ins)
    {
        return ins.OpCode.Code switch {
            Code.Stloc_0 or Code.Ldloc_0 => 0,
            Code.Stloc_1 or Code.Ldloc_1 => 1,
            Code.Stloc_2 or Code.Ldloc_2 => 2,
            Code.Stloc_3 or Code.Ldloc_3 => 3,
            Code.Stloc or Code.Stloc_S or Code.Ldloc or Code.Ldloc_S or
                Code.Ldloca or Code.Ldloca_S => ((VariableDefinition)ins.Operand).Index,
            _ => -1,
        };
    }

    static bool TargetsInterior(MethodDefinition method, HashSet<Instruction> interior)
    {
        foreach (var ins in method.Body.Instructions)
        {
            if (ins.Operand is Instruction target && interior.Contains(target)) return true;
            if (ins.Operand is Instruction[] targets && targets.Any(interior.Contains)) return true;
        }

        foreach (var handler in method.Body.ExceptionHandlers)
        {
            if (new[] { handler.TryStart, handler.TryEnd, handler.HandlerStart,
                    handler.HandlerEnd, handler.FilterStart }.Any(i => i != null && interior.Contains(i)))
                return true;
        }
        return false;
    }

    static List<Rewrite> FindSites(ModuleDefinition module)
    {
        var rewrites = new List<Rewrite>();
        var seen = new HashSet<Site>();
        foreach (var method in Methods(module).Where(m => m.HasBody))
        {
            var code = method.Body.Instructions;
            for (int i = 0; i < code.Count; ++i)
            {
                if (code[i].Operand is not MethodReference called || !IsSteamIdGetter(called))
                    continue;

                var site = Sites.SingleOrDefault(s => s.Type == method.DeclaringType.FullName &&
                    s.Method == method.Name && s.Offset == code[i].Offset);
                Check(site != null && seen.Add(site), "Unexpected Steam ID reference: " + method.FullName);
                Check(i + 4 < code.Count && code[i].OpCode == OpCodes.Call, "Incomplete path conversion");
                Check(code[i + 1].OpCode.Code is Code.Stloc or Code.Stloc_S or
                      Code.Stloc_0 or Code.Stloc_1 or Code.Stloc_2 or Code.Stloc_3,
                      "Expected storage of the Steam ID");
                Check(LocalIndex(code[i + 1]) == site!.Local &&
                      LocalIndex(code[i + 2]) == site.Local &&
                      code[i + 2].OpCode.Code is Code.Ldloca or Code.Ldloca_S &&
                      method.Body.Variables[site.Local].VariableType.FullName == "Steamworks.SteamId",
                      "Unexpected temporary in " + method.FullName);
                Check(code.Count(x => LocalIndex(x) == site.Local) == 2,
                      "Path-conversion temporary is shared: " + method.FullName);
                Check(code[i + 3].OpCode == OpCodes.Ldflda &&
                      code[i + 3].Operand is FieldReference field &&
                      field.DeclaringType.FullName == "Steamworks.SteamId" &&
                      field.Name == "Value" && field.FieldType.FullName == "System.UInt64",
                      "Expected original Steam ID value address");
                Check(code[i + 4].OpCode == OpCodes.Call &&
                      code[i + 4].Operand is MethodReference toString &&
                      toString.DeclaringType.FullName == "System.UInt64" &&
                      toString.Name == "ToString" && toString.HasThis &&
                      toString.Parameters.Count == 0 &&
                      toString.ReturnType.FullName == "System.String",
                      "Expected original UInt64 string conversion");
                Check(!TargetsInterior(method, code.Skip(i + 1).Take(4).ToHashSet()),
                      "Unexpected branch or exception-handler target in the path conversion");
                rewrites.Add(new Rewrite(method, i));
            }
        }
        Check(seen.Count == Sites.Length && rewrites.Count == Sites.Length,
              "Expected exactly the thirteen audited path conversions");
        return rewrites;
    }

    static MethodDefinition AddDirectoryHelper(ModuleDefinition module, ModuleDefinition steam,
                                               Rewrite sample)
    {
        var type = module.GetType(StorageType);
        Check(type != null && type.Methods.All(m => m.Name != HelperName),
              "Missing storage type or unexpected existing helper");

        var steamClient = steam.GetType("Steamworks.SteamClient");
        var valid = steamClient.Methods.Single(m => m.Name == "get_IsValid" &&
            !m.HasThis && m.Parameters.Count == 0 && m.ReturnType.FullName == "System.Boolean");
        Check(valid.IsPublic && valid.IsStatic, "Genuine Steam validity getter changed");

        var original = sample.Method.Body.Instructions;
        var getter = (MethodReference)original[sample.Index].Operand;
        var value = (FieldReference)original[sample.Index + 3].Operand;
        var toString = (MethodReference)original[sample.Index + 4].Operand;

        // Only a directory-name choice. A valid Steam session retains the original
        // directory name, including the original UInt64 conversion.
        var helper = new MethodDefinition(HelperName,
            MethodAttributes.Assembly | MethodAttributes.Static | MethodAttributes.HideBySig,
            module.TypeSystem.String);
        type!.Methods.Add(helper);
        helper.Body.InitLocals = true;
        helper.Body.Variables.Add(new VariableDefinition(getter.ReturnType));
        var il = helper.Body.GetILProcessor();
        var originalPath = Instruction.Create(OpCodes.Call, getter);
        il.Append(Instruction.Create(OpCodes.Call, module.ImportReference(valid)));
        il.Append(Instruction.Create(OpCodes.Brtrue_S, originalPath));
        il.Append(Instruction.Create(OpCodes.Ldstr, "LocalProfile"));
        il.Append(Instruction.Create(OpCodes.Ret));
        il.Append(originalPath);
        il.Append(Instruction.Create(OpCodes.Stloc_0));
        il.Append(Instruction.Create(OpCodes.Ldloca_S, helper.Body.Variables[0]));
        il.Append(Instruction.Create(OpCodes.Ldflda, value));
        il.Append(Instruction.Create(OpCodes.Call, toString));
        il.Append(Instruction.Create(OpCodes.Ret));
        return helper;
    }

    static void AddIntroFallback(ModuleDefinition module, ModuleDefinition mscorlib,
                                 Dictionary<string, MethodSnapshot> expected)
    {
        var intro = module.GetType("MenuIntroPanel");
        var update = intro.Methods.Single(m => m.Name == "Update" && m.Parameters.Count == 0);
        var completion = intro.Methods.Single(m => m.Name == "OnSeekComplete" && m.Parameters.Count == 1);
        var video = intro.Fields.Single(f => f.Name == "m_VideoPlayer");
        var state = module.GetType("MainMenuPanel").Methods.Single(m => m.Name == "get_State");
        var shown = state.ReturnType.Resolve().Fields.Single(f => f.Name == "Shown");
        Check(Convert.ToInt32(shown.Constant) == 1 && state.HasThis && state.Parameters.Count == 0,
              "Unexpected original menu Shown state");
        Check(video.FieldType.FullName == "UnityEngine.Video.VideoPlayer" &&
              completion.HasThis && completion.ReturnType.FullName == "System.Void" &&
              completion.Parameters[0].ParameterType.FullName == video.FieldType.FullName,
              "Unexpected movie completion signature");

        var completed = completion.Body.Instructions;
        Check(completed.Select(i => i.OpCode.Code).SequenceEqual(
                new[] { Code.Call, Code.Ldc_I4_0, Code.Callvirt, Code.Pop, Code.Ret }) &&
              completed[0].Operand is MethodReference manager &&
              manager.DeclaringType.FullName == "MainMenuManager" && manager.Name == "get_Instance" &&
              completed[2].Operand is GenericInstanceMethod show &&
              show.DeclaringType.FullName == "MainMenuManager" && show.Name == "ShowPanel" &&
              show.GenericArguments.Count == 1 && show.GenericArguments[0].FullName == "MenuTitlePanel",
              "Original movie completion no longer enters the title panel");

        var original = update.Body.Instructions.ToArray();
        Check(update.Body.Variables.Count == 0 && update.Body.ExceptionHandlers.Count == 0 &&
              original.Select(i => i.Offset).SequenceEqual(new[] { 0, 1, 6, 7, 12, 14, 19, 21, 26, 31 }) &&
              original.Select(i => i.OpCode.Code).SequenceEqual(new[] {
                  Code.Ldarg_0, Code.Ldfld, Code.Ldarg_0, Code.Call, Code.Brtrue_S,
                  Code.Ldc_R4, Code.Br_S, Code.Ldc_R4, Code.Callvirt, Code.Ret
              }) &&
              original[1].Operand is FieldReference skipText &&
              skipText.DeclaringType.FullName == "MenuIntroPanel" && skipText.Name == "m_SkipTextCanvasGroup" &&
              original[3].Operand is MethodReference canSkip &&
              canSkip.DeclaringType.FullName == "MenuIntroPanel" && canSkip.Name == "get_CanBeSkipped" &&
              ReferenceEquals(original[4].Operand, original[7]) &&
              ReferenceEquals(original[6].Operand, original[8]) &&
              (float)original[5].Operand == 0f && (float)original[7].Operand == 1f &&
              original[8].Operand is MethodReference alpha &&
              alpha.DeclaringType.FullName == "UnityEngine.CanvasGroup" && alpha.Name == "set_alpha",
              "Original intro Update IL differs from the audited game build");

        var envMethod = mscorlib.GetType("System.Environment").Methods.Single(m =>
            m.Name == "GetEnvironmentVariable" && m.IsPublic && m.IsStatic &&
            m.ReturnType.FullName == "System.String" && m.Parameters.Count == 1 &&
            m.Parameters[0].ParameterType.FullName == "System.String");
        var equalsMethod = mscorlib.GetType("System.String").Methods.Single(m =>
            m.Name == "op_Equality" && m.IsPublic && m.IsStatic &&
            m.ReturnType.FullName == "System.Boolean" && m.Parameters.Count == 2 &&
            m.Parameters.All(p => p.ParameterType.FullName == "System.String"));

        // The currently translated host lacks a Windows Media Foundation video
        // backend. Complete the original panel transition after it becomes Shown.
        // On a host with video support, run the original Update as issued.
        var prefix = new[] {
            Instruction.Create(OpCodes.Ldstr, "PCNATIVE_INTRO_UNAVAILABLE"),
            Instruction.Create(OpCodes.Call, module.ImportReference(envMethod)),
            Instruction.Create(OpCodes.Ldstr, "1"),
            Instruction.Create(OpCodes.Call, module.ImportReference(equalsMethod)),
            Instruction.Create(OpCodes.Brfalse_S, original[0]),
            Instruction.Create(OpCodes.Ldarg_0),
            Instruction.Create(OpCodes.Call, state),
            Instruction.Create(OpCodes.Ldc_I4_1),
            Instruction.Create(OpCodes.Bne_Un_S, original[0]),
            Instruction.Create(OpCodes.Ldarg_0),
            Instruction.Create(OpCodes.Ldarg_0),
            Instruction.Create(OpCodes.Ldfld, video),
            Instruction.Create(OpCodes.Call, completion),
            Instruction.Create(OpCodes.Ret),
        };
        var processor = update.Body.GetILProcessor();
        foreach (var instruction in prefix)
            processor.InsertBefore(original[0], instruction);

        var snapshot = expected[update.FullName];
        var old = snapshot.Instructions.ToArray();
        // Branch target indices shift by the prefix length. Keep every other
        // original instruction and operand signature exactly as captured.
        old[4] = Code.Brtrue_S + "|branch:" + (prefix.Length + 7);
        old[6] = Code.Br_S + "|branch:" + (prefix.Length + 8);
        expected[update.FullName] = snapshot with {
            Instructions = prefix.Select(i => InstructionSignature(update, i)).Concat(old).ToArray()
        };
    }

    static void PatchGraphicsOptions(ModuleDefinition module,
                                     Dictionary<string, MethodSnapshot> expected)
    {
        var options = module.GetType("OptionManager");
        var initialize = options.Methods.Single(m => m.Name == ".cctor");
        var original = initialize.Body.Instructions.ToArray();
        var frameRates = options.Fields.Single(f => f.Name == "s_availableFrameRates");
        Check(initialize.Body.Variables.Count == 0 &&
              initialize.Body.ExceptionHandlers.Count == 0 &&
              original.Take(6).Select(i => i.OpCode.Code).SequenceEqual(new[] {
                  Code.Ldc_I4_5, Code.Newarr, Code.Dup, Code.Ldtoken, Code.Call, Code.Stsfld
              }) &&
              original.Take(6).Select(i => i.Offset).SequenceEqual(new[] {
                  0, 1, 6, 7, 12, 17
              }) &&
              original[1].Operand is TypeReference element && element.FullName == "System.Int32" &&
              frameRates.IsStatic && frameRates.IsInitOnly && frameRates.FieldType.FullName == "System.Int32[]" &&
              original[5].Operand is FieldReference output && output.FullName == frameRates.FullName &&
              original[3].Operand is FieldReference initialData &&
              initialData.Resolve().InitialValue.SequenceEqual(
                  new[] { 30, 60, 90, 120, -1 }.SelectMany(value => BitConverter.GetBytes(value))) &&
              original[4].Operand is MethodReference initializeArray &&
              initializeArray.DeclaringType.FullName == "System.Runtime.CompilerServices.RuntimeHelpers" &&
              initializeArray.Name == "InitializeArray" && initializeArray.Parameters.Count == 2 &&
              !TargetsInterior(initialize, original.Take(5).ToHashSet()),
              "Original FPS array initialization differs from the audited game build");

        // All dropdown, persistence and target-frame-rate logic reads this array
        // by value. Populate the expanded array directly so the original
        // compiler-generated static data and other fields stay untouched.
        var values = new[] { 30, 50, 60, 90, 120, -1 };
        var array = new List<Instruction> {
            Instruction.Create(OpCodes.Ldc_I4, values.Length),
            Instruction.Create(OpCodes.Newarr, module.TypeSystem.Int32)
        };
        for (int i = 0; i < values.Length; ++i)
        {
            array.Add(Instruction.Create(OpCodes.Dup));
            array.Add(Instruction.Create(OpCodes.Ldc_I4, i));
            array.Add(Instruction.Create(OpCodes.Ldc_I4, values[i]));
            array.Add(Instruction.Create(OpCodes.Stelem_I4));
        }
        var processor = initialize.Body.GetILProcessor();
        foreach (var instruction in array) processor.InsertBefore(original[5], instruction);
        foreach (var instruction in original.Take(5)) processor.Remove(instruction);
        var initSnapshot = expected[initialize.FullName];
        expected[initialize.FullName] = initSnapshot with {
            Instructions = array.Select(i => InstructionSignature(initialize, i))
                .Concat(initSnapshot.Instructions.Skip(5)).ToArray()
        };

        // Unity provides the display modes via its usual Screen.resolutions API.
        // Remove the original >= 16:9 gate so the original grouping and ordering
        // continue to handle every reported mode, including 16:10 Retina.
        var resolutions = options.Methods.Single(m => m.Name == "GetAvailableResolutions");
        var code = resolutions.Body.Instructions;
        int first = code.IndexOf(code.Single(i => i.Offset == 0x0018));
        var filter = code.Skip(first).Take(11).ToArray();
        Check(resolutions.Body.ExceptionHandlers.Count == 0 &&
              filter.Select(i => i.Offset).SequenceEqual(new[] {
                  0x18, 0x1a, 0x1f, 0x20, 0x22, 0x27, 0x28, 0x29, 0x2e, 0x2f, 0x34
              }) &&
              filter.Select(i => i.OpCode.Code).SequenceEqual(new[] {
                  Code.Ldloca_S, Code.Call, Code.Conv_R4, Code.Ldloca_S, Code.Call, Code.Conv_R4,
                  Code.Div, Code.Ldc_R4, Code.Add, Code.Ldc_R4, Code.Blt_Un_S
              }) &&
              code[0].Operand is MethodReference getModes &&
              getModes.DeclaringType.FullName == "UnityEngine.Screen" && getModes.Name == "get_resolutions" &&
              LocalIndex(filter[0]) == 3 && LocalIndex(filter[3]) == 3 &&
              filter[1].Operand is MethodReference getWidth &&
              getWidth.DeclaringType.FullName == "UnityEngine.Resolution" && getWidth.Name == "get_width" &&
              filter[4].Operand is MethodReference getHeight &&
              getHeight.DeclaringType.FullName == "UnityEngine.Resolution" && getHeight.Name == "get_height" &&
              (float)filter[7].Operand == 0.001f && (float)filter[9].Operand == 1.7777778f &&
              ReferenceEquals(filter[10].Operand, code[first + 14]) &&
              code[first + 11].OpCode == OpCodes.Ldloc_0 &&
              code[first + 12].OpCode == OpCodes.Ldloc_3 &&
              code[first + 13].Operand is MethodReference listAdd &&
              listAdd.DeclaringType.FullName ==
                  "System.Collections.Generic.List`1<UnityEngine.Resolution>" &&
              listAdd.Name == "Add" && !TargetsInterior(resolutions, filter.ToHashSet()),
              "Original resolution aspect filter differs from the audited game build");
        for (int i = first; i < first + filter.Length; ++i)
        {
            expected[resolutions.FullName].Instructions[i] = Code.Nop + "|";
            code[i].OpCode = OpCodes.Nop;
            code[i].Operand = null;
        }
    }

    static string Signature(TypeReference type) =>
        type.FullName + "@" + (type.Scope?.Name ?? "");

    static string Signature(MethodReference method) =>
        method.FullName + "@" + (method.DeclaringType.Scope?.Name ?? "");

    static string OperandSignature(MethodDefinition method, object? operand)
    {
        string Target(Instruction ins) => method.Body.Instructions.IndexOf(ins).ToString();
        return operand switch {
            null => "",
            Instruction target => "branch:" + Target(target),
            Instruction[] targets => "switch:" + string.Join(",", targets.Select(Target)),
            VariableDefinition local => "local:" + local.Index + ":" + Signature(local.VariableType),
            ParameterDefinition arg => "arg:" + arg.Index + ":" + Signature(arg.ParameterType),
            MethodReference called => "method:" + Signature(called),
            FieldReference field => "field:" + field.FullName + "@" + (field.DeclaringType.Scope?.Name ?? ""),
            TypeReference type => "type:" + Signature(type),
            CallSite callSite => "callsite:" + callSite.FullName,
            string text => "string:" + text,
            float f => "float:" + BitConverter.SingleToInt32Bits(f),
            double f => "double:" + BitConverter.DoubleToInt64Bits(f),
            IFormattable n => n.GetType().FullName + ":" + n.ToString(null, CultureInfo.InvariantCulture),
            _ => throw new InvalidDataException("Unknown IL operand: " + operand.GetType()),
        };
    }

    static string InstructionSignature(MethodDefinition method, Instruction ins) =>
        ins.OpCode.Code + "|" + OperandSignature(method, ins.Operand);

    static MethodSnapshot Capture(MethodDefinition method)
    {
        string header = method.FullName + "|" + method.Attributes + "|" + method.ImplAttributes +
            "|" + method.CallingConvention + "|" + method.HasBody;
        if (!method.HasBody) return new(header, Array.Empty<string>(), Array.Empty<string>(), Array.Empty<string>());
        var body = method.Body;
        string Target(Instruction? ins) => ins == null ? "end" :
            body.Instructions.IndexOf(ins).ToString();
        return new(header + "|" + body.InitLocals,
            body.Variables.Select(v => Signature(v.VariableType)).ToArray(),
            body.ExceptionHandlers.Select(h => string.Join("|", h.HandlerType,
                h.CatchType == null ? "" : Signature(h.CatchType),
                Target(h.TryStart), Target(h.TryEnd), Target(h.HandlerStart),
                Target(h.HandlerEnd), Target(h.FilterStart))).ToArray(),
            body.Instructions.Select(i => InstructionSignature(method, i)).ToArray());
    }

    static Dictionary<string, MethodSnapshot> CaptureMethods(ModuleDefinition module) =>
        Methods(module).ToDictionary(m => m.FullName, Capture);

    static string[] CaptureShape(ModuleDefinition module)
    {
        var result = new List<string> {
            module.Assembly.Name.FullName, module.Name, module.RuntimeVersion, module.Kind.ToString(),
            module.Attributes.ToString(), module.Mvid.ToString()
        };
        result.AddRange(module.AssemblyReferences.Select(r => r.FullName).OrderBy(n => n));
        foreach (var type in Types(module))
        {
            result.Add("type:" + type.FullName + "|" + type.Attributes + "|" +
                (type.BaseType == null ? "" : Signature(type.BaseType)));
            result.AddRange(type.Fields.Select(f => "field:" + f.FullName + "|" + f.Attributes));
            result.AddRange(type.Properties.Select(p => "property:" + p.FullName + "|" + p.Attributes));
            result.AddRange(type.Events.Select(e => "event:" + e.FullName + "|" + e.Attributes));
        }
        return result.ToArray();
    }

    static void CompareMethods(Dictionary<string, MethodSnapshot> expected, ModuleDefinition module)
    {
        var actual = CaptureMethods(module);
        Check(expected.Count == actual.Count, "Unexpected change in method count");
        foreach (var (name, before) in expected)
        {
            Check(actual.TryGetValue(name, out var after), "Missing method: " + name);
            Check(before.Header == after!.Header && before.Locals.SequenceEqual(after.Locals) &&
                  before.Handlers.SequenceEqual(after.Handlers),
                  "Unexpected method metadata change: " + name);
            Check(before.Instructions.SequenceEqual(after.Instructions),
                  "Unexpected IL change: " + name);
        }
    }

    static ModuleDefinition Read(string path, IAssemblyResolver resolver) =>
        ModuleDefinition.ReadModule(path, new ReaderParameters {
            ReadWrite = false, InMemory = true, ReadSymbols = false, AssemblyResolver = resolver
        });

    static int Main(string[] args)
    {
        if (args.Length != 3)
        {
            Console.Error.WriteLine("Usage: local_profile <Managed-directory> <inputs.json> <new-assembly>");
            return 2;
        }

        string output = Path.GetFullPath(args[2]);
        string pending = output + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            Check(!File.Exists(output), "Separate output already exists: " + output);
            string game = Path.Combine(args[0], GameAssembly);
            string steam = Path.Combine(args[0], SteamAssembly);
            string core = Path.Combine(args[0], "mscorlib.dll");
            using var manifest = JsonDocument.Parse(File.ReadAllText(args[1]));
            var pins = manifest.RootElement.GetProperty("managed_and_metadata");
            VerifyInput(game, pins);
            VerifyInput(steam, pins);
            VerifyInput(core, pins);
            using var resolver = new DefaultAssemblyResolver();
            resolver.AddSearchDirectory(Path.GetFullPath(args[0]));
            using var module = Read(game, resolver);
            using var steamModule = Read(steam, resolver);
            using var coreModule = Read(core, resolver);

            var shape = CaptureShape(module);
            var expected = CaptureMethods(module);
            var rewrites = FindSites(module);
            var helper = AddDirectoryHelper(module, steamModule, rewrites[0]);
            expected.Add(helper.FullName, Capture(helper));

            foreach (var rewrite in rewrites)
            {
                var instructions = rewrite.Method.Body.Instructions;
                expected[rewrite.Method.FullName].Instructions[rewrite.Index] =
                    Code.Call + "|method:" + Signature(helper);
                instructions[rewrite.Index].OpCode = OpCodes.Call;
                instructions[rewrite.Index].Operand = helper;
                for (int i = rewrite.Index + 1; i < rewrite.Index + 5; ++i)
                {
                    expected[rewrite.Method.FullName].Instructions[i] = Code.Nop + "|";
                    instructions[i].OpCode = OpCodes.Nop;
                    instructions[i].Operand = null;
                }
            }

            AddIntroFallback(module, coreModule, expected);
            PatchGraphicsOptions(module, expected);
            Check(shape.SequenceEqual(CaptureShape(module)), "Unexpected assembly metadata change");
            CompareMethods(expected, module);
            module.Write(pending, new WriterParameters { WriteSymbols = false });

            // Re-read the emitted assembly and compare normalized IL, local signatures
            // and exception-table targets for every original method plus the helper.
            using (var written = Read(pending, resolver))
            {
                Check(shape.SequenceEqual(CaptureShape(written)), "Written assembly metadata changed");
                CompareMethods(expected, written);
            }
            VerifyInput(game, pins);
            VerifyInput(steam, pins);
            VerifyInput(core, pins);
            File.Move(pending, output);
            Console.WriteLine($"Verified {rewrites.Count} filesystem conversions, one directory helper, " +
                              "one conditional intro Update prefix, one six-value FPS array, one removed aspect-ratio gate, " +
                              $"{expected.Count - rewrites.Count - 4} unchanged original methods " +
                              "and three unchanged input hashes.");
            Console.WriteLine("Output SHA-256: " + Hash(output));
            return 0;
        }
        catch (Exception err)
        {
            Console.Error.WriteLine(err.Message);
            return 1;
        }
        finally
        {
            if (File.Exists(pending)) File.Delete(pending);
        }
    }
}
