// Setup is invoked explicitly by the user. The normal MCP endpoint never edits config.
using System;
using System.IO;
using System.Text;
using System.Linq;
using System.Text.RegularExpressions;
using System.Diagnostics;
using System.Reflection;
using System.Collections.Generic;
using Map = System.Collections.Generic.Dictionary<string,object>;

static partial class Bridge
{
    const string StartMark = "# AI Sketch Bridge | offline adapter 1.0 | begin";
    const string EndMark = "# AI Sketch Bridge | offline adapter 1.0 | end";
    static readonly string Self = Assembly.GetExecutingAssembly().Location;
    static readonly string Local = Environment.GetEnvironmentVariable("LOCALAPPDATA")
        ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    static readonly string CodexDir = Environment.GetEnvironmentVariable("CODEX_HOME") ?? Path.Combine(Home,".codex");
    static readonly string Target = Path.Combine(Local,"AI-Sketch-Bridge","1.0","Bridge.exe");
    static readonly string Config = Path.Combine(CodexDir,"config.toml");
    static readonly string AntigravityDir = Path.Combine(Home,".gemini","config");
    static readonly string AntigravityConfig = Path.Combine(AntigravityDir,"mcp_config.json");

    static string Block(string newline) {
        string path = Target.Replace('\\','/');
        Require(Path.IsPathRooted(Target) && !path.Any(Char.IsControl) && !path.Contains("\""),"Invalid local program path.");
        return String.Join(newline,new []{
            StartMark,
            "[mcp_servers.ai-sketch-bridge]",
            "command = \"" + path + "\"",
            "enabled = true",
            "startup_timeout_sec = 15",
            "tool_timeout_sec = 60",
            EndMark
        });
    }
    static string ConfigText() {
        if (!File.Exists(Config)) return "";
        Require(Plain(Config), "config.toml is a link. No change made.");
        return Utf8.GetString(File.ReadAllBytes(Config));
    }
    static void SaveConfig(string before,string after) {
        Directory.CreateDirectory(CodexDir);
        string tmp = Path.Combine(CodexDir, "ai-sketch-"+Guid.NewGuid().ToString("N")+".tmp");
        string backup = Config+".bak-sketch-"+DateTime.UtcNow.ToString("yyyyMMdd-HHmmss-fffffff");
        try {
            File.WriteAllText(tmp,after,Utf8);
            Require(ConfigText()==before, "Config changed during setup. Close Settings and try again.");
            if(File.Exists(Config)) {
                File.Replace(tmp,Config,backup);
                Console.WriteLine("Ban sao luu: " + backup);
            } else File.Move(tmp,Config);
        } finally { RemoveOwnFile(tmp); }
    }
    static string OwnBlock(string text) {
        foreach(string eol in new[]{"\r\n","\n"}) {
            string block=eol+Block(eol)+eol;
            if(text.Contains(block)) return block;
        }
        return null;
    }
    static string Plan(string text,bool remove) {
        var block = OwnBlock(text);
        if (block != null) {
            int pos=text.IndexOf(block,StringComparison.Ordinal);
            Require(text.LastIndexOf(block,StringComparison.Ordinal)==pos, "Duplicate entries. No change made.");
            string rest=text.Remove(pos,block.Length);
            Require(!Regex.IsMatch(rest, @"(?im)^\s*\[[^\r\n#]*ai-sketch-bridge\b"), "Duplicate server name. No change made.");
            if(!remove) return text;
            var tail=text.Substring(pos+block.Length);
            Require(Regex.IsMatch(tail,@"\A(?:[ \t]*(?:#[^\r\n]*)?\r?\n)*[ \t]*(?:\[|#|\z)"),"Settings were edited. No change made.");
            if (pos>0 && text[pos-1]!='\n' && tail.Length>0) rest=rest.Insert(pos,"\r\n");
            return rest;
        }
        Require(!text.Contains(StartMark) && !text.Contains(EndMark) &&
            !Regex.IsMatch(text.TrimStart('\uFEFF'),@"(?im)^\s*(?:\[[^\r\n#]*ai-sketch-bridge\b|mcp_servers\s*=|[""']?ai-sketch-bridge[""']?\s*=|mcp_servers\s*\.\s*[""']?ai-sketch-bridge\b)"),
            "An existing or customized MCP entry was found. No change made. Check Settings > MCP servers.");
        if(remove) return text;
        string nl=text.Contains("\n") && !text.Contains("\r\n") ? "\n" : "\r\n";
        return text+nl+Block(nl)+nl;
    }
    static void CleanupOldBinaries(string dir) {
        if (!Directory.Exists(dir) || !Plain(dir)) return;
        foreach (string pattern in new[] { "Bridge.exe.old-*", "Bridge.exe~*.TMP" }) {
            foreach (string stale in Directory.GetFiles(dir, pattern)) RemoveOwnFile(stale);
        }
    }
    static void Deploy() {
        var dest=Path.GetDirectoryName(Target);
        Directory.CreateDirectory(dest);
        Require(Plain(dest),"Installation directory is a link.");
        CleanupOldBinaries(dest);
        if(File.Exists(Target)) {
            Require(Plain(Target),"Unexpected link at installation path.");
            if(File.ReadAllBytes(Self).SequenceEqual(File.ReadAllBytes(Target))) return;
        }
        string tmp = Path.Combine(dest,Guid.NewGuid().ToString("N")+".tmp");
        try {
            File.Copy(Self,tmp,false);
            if(File.Exists(Target)) {
                try {
                    File.Replace(tmp,Target,null);
                } catch(Exception ex) {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    string oldPath = Target + ".old-" + DateTime.UtcNow.ToString("yyyyMMdd-HHmmss-fffffff");
                    File.Move(Target, oldPath);
                    File.Move(tmp, Target);
                    Console.WriteLine("[LUU Y] Bridge.exe dang chay nen da doi ten ban cu; khoi dong lai AI client de nap ban moi.");
                }
            } else File.Move(tmp,Target);
        } finally { RemoveOwnFile(tmp); }
    }
    static bool SameCommandPath(string a, string b) {
        if (String.IsNullOrWhiteSpace(a) || String.IsNullOrWhiteSpace(b)) return false;
        return String.Equals(a.Trim().Replace('\\','/'), b.Trim().Replace('\\','/'), StringComparison.OrdinalIgnoreCase);
    }
    static void AppendJson(StringBuilder sb, object val, int indent) {
        string pad = new string(' ', indent * 2);
        string childPad = new string(' ', (indent + 1) * 2);
        var map = val as Map;
        if (map != null) {
            if (map.Count == 0) { sb.Append("{}"); return; }
            sb.Append("{\n");
            int i = 0;
            foreach (var kv in map) {
                if (i++ > 0) sb.Append(",\n");
                sb.Append(childPad).Append(Json.Serialize(kv.Key)).Append(": ");
                AppendJson(sb, kv.Value, indent + 1);
            }
            sb.Append("\n").Append(pad).Append("}");
            return;
        }
        var arr = val as object[];
        if (arr != null) {
            if (arr.Length == 0) { sb.Append("[]"); return; }
            sb.Append("[\n");
            for (int i = 0; i < arr.Length; i++) {
                if (i > 0) sb.Append(",\n");
                sb.Append(childPad);
                AppendJson(sb, arr[i], indent + 1);
            }
            sb.Append("\n").Append(pad).Append("]");
            return;
        }
        sb.Append(Json.Serialize(val));
    }
    static string FormatJson(Map root) {
        var sb = new StringBuilder();
        AppendJson(sb, root, 0);
        sb.Append("\n");
        return sb.ToString();
    }
    static bool HasAntigravityEntry() {
        if (!File.Exists(AntigravityConfig) || !Plain(AntigravityConfig)) return false;
        string raw = Utf8.GetString(File.ReadAllBytes(AntigravityConfig));
        if (String.IsNullOrWhiteSpace(raw)) return false;
        try {
            var root = Parse(raw);
            var servers = Read(root, "mcpServers") as Map;
            var entry = Read(servers, Name) as Map;
            return SameCommandPath(Read(entry, "command") as string, Target);
        } catch { return false; }
    }
    static void SyncAntigravity(bool remove) {
        if (!Directory.Exists(AntigravityDir) || !Plain(AntigravityDir)) return;
        string before = "";
        if (File.Exists(AntigravityConfig)) {
            Require(Plain(AntigravityConfig), "Antigravity mcp_config.json is a link. No change made.");
            before = Utf8.GetString(File.ReadAllBytes(AntigravityConfig));
        } else if (remove) {
            return;
        }
        Map root;
        if (String.IsNullOrWhiteSpace(before)) {
            if (remove) return;
            root = new Map();
        } else {
            try { root = Parse(before); }
            catch {
                Console.WriteLine("[CAN KIEM TRA] Khong doc duoc " + AntigravityConfig + " (JSON khong hop le). Bo qua cap nhat Antigravity.");
                return;
            }
            if (root == null) {
                Console.WriteLine("[CAN KIEM TRA] " + AntigravityConfig + " khong phai JSON object. Bo qua cap nhat Antigravity.");
                return;
            }
        }
        var servers = Read(root, "mcpServers") as Map;
        if (servers == null) {
            if (remove) return;
            servers = new Map();
            root["mcpServers"] = servers;
        }
        string targetPath = Target.Replace('\\','/');
        var existing = Read(servers, Name) as Map;
        if (remove) {
            if (existing == null || !SameCommandPath(Read(existing, "command") as string, Target)) return;
            servers.Remove(Name);
        } else {
            if (existing != null) {
                string existingCmd = Read(existing, "command") as string;
                if (!SameCommandPath(existingCmd, Target)) {
                    Console.WriteLine("[LUU Y] Antigravity da co cau hinh ai-sketch-bridge tuy chinh (" + existingCmd + "). Giu nguyen.");
                    return;
                }
                if (Read(existing, "args") is object[]) {
                    Console.WriteLine("[OK] ANTIGRAVITY/  " + AntigravityConfig);
                    return;
                }
            }
            servers[Name] = new Map { { "command", targetPath }, { "args", new object[0] } };
        }
        string after = FormatJson(root);
        string tmp = Path.Combine(AntigravityDir, "ai-sketch-" + Guid.NewGuid().ToString("N") + ".tmp");
        string backup = AntigravityConfig + ".bak-sketch-" + DateTime.UtcNow.ToString("yyyyMMdd-HHmmss-fffffff");
        try {
            File.WriteAllText(tmp, after, Utf8);
            if (File.Exists(AntigravityConfig)) {
                File.Replace(tmp, AntigravityConfig, backup);
                Console.WriteLine("Ban sao luu: " + backup);
            } else File.Move(tmp, AntigravityConfig);
        } finally { RemoveOwnFile(tmp); }
        Console.WriteLine(remove
            ? "[OK] Da go dang ky MCP trong Antigravity (" + AntigravityConfig + ")."
            : "[OK] ANTIGRAVITY/  " + AntigravityConfig);
    }
    static bool VersionAtLeast(string text, int major, int minor) {
        System.Version parsed;
        return !String.IsNullOrEmpty(text) && System.Version.TryParse(text, out parsed)
            && parsed >= new System.Version(major, minor);
    }
    static Map Request(Process proc,int id,string method,object parameters) {
        proc.StandardInput.WriteLine(Json.Serialize(new {jsonrpc="2.0",id=id,method=method,@params=parameters}));
        proc.StandardInput.Flush();
        var task = proc.StandardOutput.ReadLineAsync();
        Require(task.Wait(13000) && task.Result!=null, "No response from the MCP process.");
        var res = Parse(task.Result);
        Require(Object.Equals(Read(res,"id"),id) && Read(res,"result") is Map, "MCP response failed for "+method);
        return (Map)res["result"];
    }
    static void SaveRemoteConfigFile(string endpoint, string encryptedToken, bool approvedCustomHost) {
        Directory.CreateDirectory(RemoteDir);
        Require(Plain(RemoteDir), "Remote config directory is a link.");
        if (File.Exists(RemoteConfigFile)) Require(Plain(RemoteConfigFile), "remote.json is a link.");
        var map = new Map { { "endpoint", endpoint } };
        if (approvedCustomHost) {
            map["approved_custom_host"] = true;
        }
        if (!String.IsNullOrWhiteSpace(encryptedToken)) {
            map["token_dpapi"] = encryptedToken;
        }
        string content = FormatJson(map);
        string tmp = Path.Combine(RemoteDir, "remote-" + Guid.NewGuid().ToString("N") + ".tmp");
        try {
            File.WriteAllText(tmp, content, Utf8);
            if (File.Exists(RemoteConfigFile)) {
                File.Replace(tmp, RemoteConfigFile, null);
            } else {
                File.Move(tmp, RemoteConfigFile);
            }
        } finally { RemoveOwnFile(tmp); }
    }
    static string ReadMaskedLine() {
        var sb = new StringBuilder();
        while (true) {
            ConsoleKeyInfo key = Console.ReadKey(true);
            if (key.Key == ConsoleKey.Enter) {
                Console.WriteLine();
                break;
            }
            if (key.Key == ConsoleKey.Backspace) {
                if (sb.Length > 0) {
                    sb.Length--;
                    Console.Write("\b \b");
                }
            } else if (key.Key == ConsoleKey.Escape) {
                Console.WriteLine();
                return "";
            } else if (!Char.IsControl(key.KeyChar)) {
                sb.Append(key.KeyChar);
                Console.Write("*");
            }
        }
        return sb.ToString();
    }
    static string MaskTokenHint(string token) {
        if (String.IsNullOrWhiteSpace(token)) return "(not set)";
        string t = token.Trim();
        if (t.Length >= 16) return t.Substring(0, 9) + "****" + t.Substring(t.Length - 4);
        if (t.Length >= 8) return t.Substring(0, 2) + "****" + t.Substring(t.Length - 2);
        return "****";
    }
    static void TestRemoteConnection() {
        RemoteConfig cfg = ResolveRemoteConfig();
        if (cfg == null) {
            Console.WriteLine("[INFO] REMOTE   /  Che do Offline (chua cau hinh API Token; 16 cong cu cuc bo).");
            return;
        }
        Uri uri = new Uri(cfg.Endpoint);
        Console.WriteLine("Remote host     " + uri.Host + (cfg.FromEnv ? " (env)" : " (DPAPI)"));
        Console.WriteLine("API Token       " + MaskTokenHint(cfg.Token));
        try {
            RemoteInitialize(cfg, Protocols[0], 2500);
            Map res = RemoteRpc(cfg, "tools/call", new { name = "remote_status", arguments = new Map() }, 5000);
            string summary = "Connected";
            var content = Read(res, "content") as object[];
            if (content != null && content.Length > 0) {
                string text = Read(content[0] as Map, "text") as string;
                if (!String.IsNullOrWhiteSpace(text)) {
                    summary = text.Replace("\r", " ").Replace("\n", " ").Trim();
                    if (summary.Length > 180) summary = summary.Substring(0, 177) + "...";
                }
            }
            if (Object.Equals(Read(res, "isError"), true)) {
                Console.WriteLine("[CAN KIEM TRA] REMOTE /  " + summary);
            } else {
                Console.WriteLine("[OK] REMOTE     /  " + summary);
            }
        } catch (Exception ex) {
            Console.WriteLine("[CAN KIEM TRA] REMOTE /  " + ex.Message);
        }
    }
    static void SetTokenFlow(string rawToken) {
        string token = (rawToken ?? "").Trim();
        Require(token.Length > 0 && !token.Any(Char.IsControl), "API token must be non-empty and contain no control characters.");
        Map existing = ReadRemoteConfigFile();
        string endpoint = Read(existing, "endpoint") as string ?? DefaultRemoteUrl;
        Uri uri = ValidateRemoteUrl(endpoint);
        bool approvedCustom = !IsDefaultRemoteHost(uri) && Object.Equals(Read(existing, "approved_custom_host"), true);
        if (!IsDefaultRemoteHost(uri) && !approvedCustom) {
            throw new InvalidDataException("Custom remote host '" + uri.Host + "' is not approved. Run --remote-url with --allow-custom-host first.");
        }
        string encrypted = ProtectToken(token);
        SaveRemoteConfigFile(uri.AbsoluteUri, encrypted, approvedCustom);
        Console.WriteLine("[OK] TOKEN      /  Da ma hoa DPAPI va luu tai " + RemoteConfigFile);
        TestRemoteConnection();
        Console.WriteLine("[LUU Y] Khoi dong lai AI client (ChatGPT / Antigravity / Codex / Claude) de nap danh sach cong cu moi (listChanged: false).");
    }
    static int Check(string file,bool live) {
        var si = new ProcessStartInfo(file) {
            UseShellExecute=false, CreateNoWindow=true, RedirectStandardInput=true,
            RedirectStandardOutput=true, StandardOutputEncoding=Utf8
        };
        if (!live) {
            si.EnvironmentVariables["AI_SKETCH_OFFLINE_ONLY"] = "1";
            if (si.EnvironmentVariables.ContainsKey("AI_SKETCH_REMOTE_TOKEN")) {
                si.EnvironmentVariables.Remove("AI_SKETCH_REMOTE_TOKEN");
            }
        }
        using(var proc=Process.Start(si)) {
            try {
                var hello = Request(proc,1,"initialize",new {protocolVersion=Protocols[0],capabilities=new Map(),
                    clientInfo=new {name="bridge-check",version=Version}});
                Require((Read(hello,"protocolVersion") as string)==Protocols[0], "Invalid MCP handshake.");
                proc.StandardInput.WriteLine(Json.Serialize(new {jsonrpc="2.0",method="notifications/initialized"}));
                var list = Request(proc,2,"tools/list",new Map());
                var names = ((object[])list["tools"]).Select(z=>Read(z as Map,"name") as string).ToArray();
                if (!live) {
                    Require(names.SequenceEqual(KnownTools), "Missing MCP tools.");
                    Console.WriteLine("[OK] MCP STDIO  /  " + String.Join("  +  ", KnownTools));
                    return 0;
                }
                Require(KnownTools.All(k => names.Contains(k)), "Missing local MCP tools.");
                int remoteCount = names.Length - KnownTools.Length;
                Console.WriteLine("[OK] MCP STDIO  /  " + KnownTools.Length + " local" + (remoteCount > 0 ? " + " + remoteCount + " remote" : " (offline)"));
                var res = Request(proc,3,"tools/call", new {name="model_info",arguments=new Map()});
                if(Object.Equals(Read(res,"isError"),true)) {
                    Console.WriteLine("[CAN KIEM TRA] " + Read(((object[])res["content"])[0] as Map,"text"));
                    Console.WriteLine("Mo 1 cua so SketchUp, bat Start bridge, bam OK. Sau do chay Kiem-tra.cmd.");
                    return 2;
                }
                Map result = res["structuredContent"] as Map;
                string title = Read(result,"title") as string;
                Require(title != null && Read(result,"selected_count") is int,"No valid model_info reply.");
                Console.WriteLine("[OK] SKETCHUP   /  " + Read(result,"version"));
                string extVer = Read(result,"bridge_extension_version") as string;
                if (!VersionAtLeast(extVer, 0, 2)) {
                    Console.WriteLine("[CAN KIEM TRA] Extension SketchUp dang o ban cu (" + (extVer ?? "< 0.2.0") + "). Cai RBZ moi nhat va chon Reload bridge hoac khoi dong lai SketchUp.");
                    return 2;
                }
                Console.WriteLine("Extension       v" + extVer);
                Console.WriteLine("Model           " + (title.Length==0 ? "Untitled" : title));
                Console.WriteLine("Dang chon       " + result["selected_count"]);
                return 0;
            } finally {
                try {proc.StandardInput.Close();} catch(IOException){}
                if(!proc.WaitForExit(2500)) proc.Kill();
            }
        }
    }
    static int Setup(string[] args) {
        Require(args.Length>=1,"Invalid arguments.");
        switch(args[0]) {
            case "--check":
                Require(args.Length==1,"Invalid arguments.");
                if (OwnBlock(ConfigText()) != null) Console.WriteLine("[OK] CONFIG     /  "+Config);
                else Console.WriteLine("[CAN KIEM TRA] Khong thay cau hinh goc cua goi nay. Kiem tra /mcp trong ChatGPT Desktop.");
                if (HasAntigravityEntry()) Console.WriteLine("[OK] ANTIGRAVITY/  "+AntigravityConfig);
                int checkRc = Check(Self,true);
                TestRemoteConnection();
                return checkRc;
            case "--test-stdio":
                Require(args.Length==1,"Invalid arguments.");
                return Check(Self,false);
            case "--token-hint":
                Require(args.Length==1,"Invalid arguments.");
                RemoteConfig hintCfg = ResolveRemoteConfig();
                if (hintCfg == null) {
                    Console.WriteLine("(not set)");
                } else {
                    Console.WriteLine(MaskTokenHint(hintCfg.Token) + (hintCfg.FromEnv ? " (env)" : " (DPAPI)"));
                }
                return 0;
            case "--set-token":
                Require(args.Length==1,"Invalid arguments.");
                string inputToken;
                if (Console.IsInputRedirected) {
                    inputToken = Console.In.ReadLine();
                } else {
                    Console.Write("Nhap API Token cho Remote MCP: ");
                    inputToken = ReadMaskedLine();
                }
                SetTokenFlow(inputToken);
                return 0;
            case "--clear-token":
                Require(args.Length==1,"Invalid arguments.");
                RemoveOwnFile(RemoteConfigFile);
                Console.WriteLine("[OK] TOKEN      /  Da xoa API Token. Bridge chuyen ve che do Offline (16 cong cu cuc bo).");
                Console.WriteLine("[LUU Y] Khoi dong lai AI client (ChatGPT / Antigravity / Codex / Claude) de cap nhat danh sach cong cu.");
                return 0;
            case "--remote-url":
                Require(args.Length==2 || args.Length==3,"Usage: --remote-url <https://...> [--allow-custom-host]");
                bool allowCustom = args.Length == 3;
                if (allowCustom) Require(args[2] == "--allow-custom-host", "Unknown option: " + args[2]);
                Uri remoteUri = ValidateRemoteUrl(args[1]);
                Console.WriteLine("Remote host     " + remoteUri.Host);
                if (!IsDefaultRemoteHost(remoteUri) && !allowCustom) {
                    throw new InvalidDataException("Custom remote host '" + remoteUri.Host + "' requires --allow-custom-host.");
                }
                Map existingRemote = ReadRemoteConfigFile();
                string existingDpapi = Read(existingRemote, "token_dpapi") as string;
                SaveRemoteConfigFile(remoteUri.AbsoluteUri, existingDpapi, !IsDefaultRemoteHost(remoteUri) && allowCustom);
                Console.WriteLine("[OK] REMOTE URL /  " + remoteUri.AbsoluteUri);
                return 0;
            case "--install":
            case "--remove":
                Require(args.Length==1,"Invalid arguments.");
                bool remove = args[0]=="--remove";
                var before=ConfigText();
                var after=Plan(before,remove);
                if(!remove) {
                    Deploy();
                    Check(Target,false);
                }
                if(before!=after) SaveConfig(before,after);
                Require(ConfigText()==after,"Cannot verify config.toml. Check your backup.");
                SyncAntigravity(remove);
                if(remove) {
                    Console.WriteLine(before==after ? "Khong co cau hinh cua goi nay." : "[OK] Da go dong dang ky MCP. Khoi dong lai ChatGPT / Antigravity.");
                    Console.WriteLine("Plugin SketchUp va file chuong trinh duoc giu nguyen.");
                    return 0;
                }
                Console.WriteLine("[OK] CONFIG     /  "+Config);
                Console.WriteLine("Server          "+Target);
                if (!Console.IsInputRedirected) {
                    Console.WriteLine();
                    Console.Write("Nhap API Token cho Remote MCP (nhan Enter de bo qua / dung che do Offline): ");
                    string optToken = ReadMaskedLine();
                    if (!String.IsNullOrWhiteSpace(optToken)) {
                        SetTokenFlow(optToken);
                    } else {
                        Console.WriteLine("[INFO] REMOTE   /  Bo qua API Token. Dang dung che do Offline (16 cong cu cuc bo).");
                    }
                }
                int status = Check(Target,true);
                TestRemoteConnection();
                Console.WriteLine("Mo ChatGPT Desktop > Settings > MCP servers > Restart (hoac tai lai Antigravity).");
                return status;
            default: throw new InvalidDataException("Unknown option.");
        }
    }
}
