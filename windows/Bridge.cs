// Offline STDIO adapter for AI Sketch Bridge.
// .NET Framework 4.8. No listeners, accounts, network access or Ruby evaluation.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using Map = System.Collections.Generic.Dictionary<string,object>;

static partial class Bridge
{
    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    static readonly JavaScriptSerializer Json = new JavaScriptSerializer {
        MaxJsonLength = 1048576, RecursionLimit = 32
    };
    static readonly string Home = Environment.GetEnvironmentVariable("USERPROFILE")
        ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    const string Name = "ai-sketch-bridge";
    const string Version = "1.2.0";
    static readonly string[] Protocols = { "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };
    static object Read(Map m, string key) {
        object v;
        return m != null && m.TryGetValue(key, out v) ? v : null;
    }
    static Map Parse(string s) { return Json.DeserializeObject(s) as Map; }
    static void Require(bool cond, string why) {
        if (!cond) throw new InvalidDataException(why);
    }
    static bool Plain(string p) {
        return (File.GetAttributes(p) & FileAttributes.ReparsePoint) == 0;
    }
    static string LiveSession() {
        string root = Path.Combine(Home, ".ai_sketch_bridge");
        var live = new List<string>();
        if (Directory.Exists(root) && Plain(root)) {
            foreach(string dir in Directory.GetDirectories(root)) {
                if(!Regex.IsMatch(Path.GetFileName(dir), @"\A[a-f0-9]{32}\z")) continue;
                try {
                    var beat = Path.Combine(dir, "alive");
                    if(!Plain(dir) || !File.Exists(beat) || !Plain(beat)) continue;
                    var age = (DateTime.UtcNow - File.GetLastWriteTimeUtc(beat)).TotalSeconds;
                    if(age >= -2 && age < 15) live.Add(dir);
                } catch(FileNotFoundException) {} catch(DirectoryNotFoundException) {}
            }
        }
        Require(live.Count > 0, "Open one SketchUp window, select Extensions > AI Sketch Bridge > Start bridge and close the OK dialog.");
        Require(live.Count == 1, "More than one active bridge. Keep Start bridge enabled in exactly one SketchUp window.");
        return live[0];
    }
    static void Vector(object value, bool size) {
        var v = value as object[];
        Require(v != null && v.Length == 3, "Each vector must contain three numbers in mm.");
        foreach(object x in v) {
            Require(x is int || x is long || x is decimal || x is double, "Use numeric coordinates.");
            double d = Convert.ToDouble(x);
            Require(Math.Abs(d) <= 1000000 && (!size || d >= 1), "Coordinate limit +/-1000000 mm. Each size must be at least 1 mm.");
        }
    }
    static void ValidateBoxes(Map args, string session) {
        var t = Read(args, "model_token") as string;
        Require(t != null && Regex.IsMatch(t, @"\A[a-f0-9]{32}:[0-9]+\z") &&
                t.StartsWith(Path.GetFileName(session) + ":", StringComparison.Ordinal),
                "Call model_info for the active SketchUp session first.");
        var boxes = Read(args, "boxes") as object[];
        Require(args.Count == 2 && boxes != null && boxes.Length >= 1 && boxes.Length <= 12, "Provide 1 to 12 boxes and the current model_token.");
        foreach (var item in boxes) {
            var b = item as Map;
            string label = Read(b, "name") as string;
            Require(label != null && label.Trim().Length > 0 && label.Length <= 64 && !label.Any(Char.IsControl)
                && b.Count == 3, "Use a visible box name of 1 to 64 characters and two vectors.");
            Vector(Read(b, "origin_mm"), false);
            Vector(Read(b, "size_mm"), true);
        }
    }
    static Map SessionMeta(string session) {
        string metaPath = Path.Combine(session, "meta.json");
        try {
            if (!File.Exists(metaPath) || !Plain(metaPath) || new FileInfo(metaPath).Length > 16384) return null;
            return Parse(File.ReadAllText(metaPath, Utf8));
        } catch (IOException) { return null; }
          catch (UnauthorizedAccessException) { return null; }
          catch (ArgumentException) { return null; }
    }
    static string UnsupportedToolMessage(string tool, string runningVersion) {
        string ver = String.IsNullOrEmpty(runningVersion) ? "" : " (running v" + runningVersion + ")";
        return "SketchUp is running an older AI Sketch Bridge extension in memory" + ver +
               " that does not support '" + tool + "'. Install the latest RBZ and select Extensions > AI Sketch Bridge > Reload bridge (or restart SketchUp).";
    }
    static void RemoveOwnFile(string path) {
        try { if(File.Exists(path) && Plain(path)) File.Delete(path); }
        catch(IOException) {} catch(UnauthorizedAccessException) {}
    }
    static Map Call(string tool, Map args) {
        bool edit = tool == "create_boxes" || tool == "create_extrusions";
        Require(tool == "model_info" || edit, "Unknown tool.");
        Require(args != null && (edit || args.Count == 0), "Invalid tool arguments.");
        string session = LiveSession();
        Map meta = SessionMeta(session);
        var supported = Read(meta, "tools") as object[];
        if (supported != null && !supported.Any(t => String.Equals(t as string, tool, StringComparison.Ordinal))) {
            throw new InvalidDataException(UnsupportedToolMessage(tool, Read(meta, "extension_version") as string));
        }
        int seconds = edit ? 45 : 8;
        var payload = new Map { { "tool", tool } };
        if(edit) {
            if(tool == "create_boxes") ValidateBoxes(args, session);
            else Require(args.Count == 2 && Read(args, "model_token") is string && Read(args, "profiles") is object[],
                         "Provide model_token and profiles.");
            payload["model_token"] = args["model_token"];
            string field = tool == "create_boxes" ? "boxes" : "profiles";
            payload[field] = args[field];
        }
        string prefix = Path.Combine(session, Guid.NewGuid().ToString("N"));
        string tmp = prefix+".sending", req = prefix+".request", res = prefix+".response";
        var clock = Stopwatch.StartNew();
        payload["deadline"] = (DateTime.UtcNow - new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalSeconds + seconds;
        byte[] data = Utf8.GetBytes(Json.Serialize(payload));
        Require(data.Length <= 65536, "Request exceeds 64 KiB.");
        try {
            using(var f = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                f.Write(data,0,data.Length);
            File.Move(tmp, req);
            while(clock.Elapsed.TotalSeconds < seconds) {
                if(File.Exists(res)) {
                    Require(Plain(res) && new FileInfo(res).Length <= 1048576, "Unexpected response file.");
                    Map envelope = Parse(File.ReadAllText(res, Utf8));
                    if (!Object.Equals(Read(envelope,"ok"),true)) {
                        string err = Read(envelope,"error") as string ?? "Invalid reply from SketchUp.";
                        if (err == "Unknown tool.") throw new InvalidDataException(UnsupportedToolMessage(tool, null));
                        throw new InvalidDataException(err);
                    }
                    var result = Read(envelope,"result") as Map;
                    Require(result != null, "Empty response from SketchUp.");
                    if(!edit) Require(Read(result,"title") is string && Read(result,"selected_count") is int,
                        "Missing model title or selected_count.");
                    return result;
                }
                Thread.Sleep(75);
            }
            throw new TimeoutException(edit ? "SketchUp timed out. Inspect the model before any retry." :
                "No reply in 8 seconds. Close dialogs in SketchUp and check Start bridge.");
        } catch(UnauthorizedAccessException) {
            throw new IOException("Cannot access the bridge session. Run under the same Windows account as SketchUp with access to .ai_sketch_bridge.");
        } finally {
            RemoveOwnFile(tmp); RemoveOwnFile(req); RemoveOwnFile(res);
        }
    }
    static object[] Catalog() {
        var xyz = new { type = "array", items = new {type = "number", minimum = -1000000, maximum = 1000000}, minItems = 3, maxItems = 3 };
        var dims = new { type = "array", items = new {type = "number", minimum = 1, maximum = 1000000}, minItems = 3, maxItems = 3 };
        var box = new { type = "object", additionalProperties = false, required = new[]{"name","origin_mm","size_mm"},
            properties = new { name = new {type="string", minLength=1, maxLength=64}, origin_mm = xyz, size_mm = dims } };
        return new object[] {
            new { name = "model_info", description = "Read the active SketchUp model title, selected_count, version, root_entity_count, editing_nested_group and model_token. An empty title means Untitled.",
                  inputSchema = new {type="object", properties=new Map(), additionalProperties=false},
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "create_boxes", description = "Create 1 to 12 named box groups in world coordinates (mm). Requires a recent model_info token and confirmation in SketchUp. Never retry automatically after a timeout.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","boxes"},
                      properties = new { model_token = new {type="string"}, boxes = new {type="array", minItems=1, maxItems=12, items=box} } },
                  annotations = new {readOnlyHint=false, destructiveHint=false, openWorldHint=false, idempotentHint=false} },
            new { name = "create_extrusions", description = "Draw up to 12 closed 2D profiles directly in SketchUp and extrude them as separate groups. All coordinates in mm. Local plane bases XY=(+X,+Y,+Z), XZ=(+X,+Z,+Y), YZ=(+Y,+Z,+X). Omit the closing point. Each profile must be a simple polygon. For a rounded edge use enough vertices to approximate the arc. Requires a model_info token and confirmation in SketchUp.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","profiles"},
                      properties = new { model_token = new {type="string"}, profiles = new {type="array", minItems=1, maxItems=12, items=new {
                          type="object", additionalProperties=false, required=new[]{"name","origin_mm","plane","points_mm","depth_mm"},
                          properties=new { name=new {type="string",minLength=1,maxLength=64}, origin_mm=xyz,
                              plane=new {type="string",@enum=new[]{"XY","XZ","YZ"}}, depth_mm=new {type="number",minimum=1,maximum=1000000},
                              points_mm=new {type="array",minItems=3,maxItems=96,items=new {type="array",minItems=2,maxItems=2,items=new {type="number",minimum=-1000000,maximum=1000000}}},
                              rgb=new {type="array",minItems=3,maxItems=3,items=new {type="integer",minimum=0,maximum=255}} }
                      }} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} }
        };
    }
    static void Reply(object id, object result) {
        Console.WriteLine(Json.Serialize(new { jsonrpc="2.0", id=id, result=result }));
    }
    static void Error(object id, int code, string message) {
        Console.WriteLine(Json.Serialize(new { jsonrpc="2.0", id=id, error=new {code=code,message=message} }));
    }
    static void Serve() {
        string line;
        string protocol = null;
        bool ready = false;
        while((line = Console.ReadLine()) != null) {
            if(String.IsNullOrWhiteSpace(line)) continue;
            Map msg;
            try { msg = Parse(line); } catch { Error(null,-32700,"Parse error"); continue; }
            object id = Read(msg,"id");
            string method = Read(msg,"method") as string;
            var p = Read(msg,"params") as Map;
            if((Read(msg,"jsonrpc") as string)!="2.0" || method == null) { Error(id,-32600,"Invalid request"); continue; }
            if(!msg.ContainsKey("id")) {
                if(method == "notifications/initialized" && protocol != null) ready = true;
                continue;
            }
            try {
                if(method == "initialize") {
                    string requested = Read(p,"protocolVersion") as string;
                    protocol = Protocols.Contains(requested) ? requested : Protocols[0];
                    ready = false;
                    Reply(id,new { protocolVersion=protocol, capabilities=new { tools=new { listChanged=false }},
                        serverInfo=new {name=Name, version=Version} });
                } else if(method == "ping") Reply(id, new Map());
                else if(!ready) Error(id,-32600,"Complete initialization first.");
                else if(method == "tools/list") Reply(id, new {tools=Catalog()});
                else if(method == "tools/call") {
                    string tool = Read(p,"name") as string;
                    if(tool!="model_info" && tool!="create_boxes" && tool!="create_extrusions") { Error(id,-32602,"Tool not found"); continue; }
                    var args = p.ContainsKey("arguments") ? Read(p,"arguments") as Map : new Map();
                    if(args == null) { Error(id,-32602,"arguments must be an object"); continue; }
                    try {
                        var values = Call(tool,args);
                        var result = new Map {{"content", new[]{ new { type="text", text=Json.Serialize(values) }}},{"isError",false}};
                        if(protocol=="2025-06-18" || protocol=="2025-11-25") result["structuredContent"]=values;
                        Reply(id,result);
                    } catch(Exception ex) { Reply(id, new {isError=true,content=new[]{new {type="text",text=ex.Message}}}); }
                } else Error(id,-32601,"Method not found");
            } catch(Exception) { Error(id,-32603,"Request failed."); }
        }
    }
    static int Main(string[] args) {
        try {
            if(args.Length == 0) {
                Console.SetIn(new StreamReader(Console.OpenStandardInput(),Utf8));
                Console.SetOut(new StreamWriter(Console.OpenStandardOutput(),Utf8) { AutoFlush = true });
                Serve();
                return 0;
            }
            Console.OutputEncoding = Utf8;
            return Setup(args);
        } catch(Exception ex) {
            Console.Error.WriteLine("[LOI] " + ex.Message);
            return 1;
        }
    }
}
