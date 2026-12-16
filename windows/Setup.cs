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
    static void Deploy() {
        if(File.Exists(Target)) {
            Require(Plain(Target),"Unexpected link at installation path.");
            if(File.ReadAllBytes(Self).SequenceEqual(File.ReadAllBytes(Target))) return;
        }
        var dest=Path.GetDirectoryName(Target);
        Directory.CreateDirectory(dest);
        Require(Plain(dest),"Installation directory is a link.");
        string tmp = Path.Combine(dest,Guid.NewGuid().ToString("N")+".tmp");
        try {
            File.Copy(Self,tmp,false);
            if(File.Exists(Target)) File.Replace(tmp,Target,null);
            else File.Move(tmp,Target);
        } finally { RemoveOwnFile(tmp); }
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
    static int Check(string file,bool live) {
        var si = new ProcessStartInfo(file) {
            UseShellExecute=false, CreateNoWindow=true, RedirectStandardInput=true,
            RedirectStandardOutput=true, StandardOutputEncoding=Utf8
        };
        using(var proc=Process.Start(si)) {
            try {
                var hello = Request(proc,1,"initialize",new {protocolVersion=Protocols[0],capabilities=new Map(),
                    clientInfo=new {name="bridge-check",version=Version}});
                Require((Read(hello,"protocolVersion") as string)==Protocols[0], "Invalid MCP handshake.");
                proc.StandardInput.WriteLine(Json.Serialize(new {jsonrpc="2.0",method="notifications/initialized"}));
                var list = Request(proc,2,"tools/list",new Map());
                var names = ((object[])list["tools"]).Select(z=>Read(z as Map,"name") as string).ToArray();
                Require(names.SequenceEqual(new[]{"model_info","create_boxes","create_extrusions"}), "Missing MCP tools.");
                Console.WriteLine("[OK] MCP STDIO  /  model_info  +  create_boxes  +  create_extrusions");
                if(!live) return 0;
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
                if ((Read(result,"bridge_extension_version") as string) != "0.2.0") {
                    Console.WriteLine("[CAN KIEM TRA] Cai RBZ 0.2.0 va khoi dong lai SketchUp de dung create_extrusions.");
                    return 2;
                }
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
        Require(args.Length==1,"Invalid arguments.");
        switch(args[0]) {
            case "--check":
                if (OwnBlock(ConfigText()) != null) Console.WriteLine("[OK] CONFIG     /  "+Config);
                else Console.WriteLine("[CAN KIEM TRA] Khong thay cau hinh goc cua goi nay. Kiem tra /mcp trong ChatGPT Desktop.");
                return Check(Self,true);
            case "--test-stdio": return Check(Self,false);
            case "--install":
            case "--remove":
                bool remove = args[0]=="--remove";
                var before=ConfigText();
                var after=Plan(before,remove);
                if(!remove) {
                    Deploy();
                    Check(Target,false);
                }
                if(before!=after) SaveConfig(before,after);
                Require(ConfigText()==after,"Cannot verify config.toml. Check your backup.");
                if(remove) {
                    Console.WriteLine(before==after ? "Khong co cau hinh cua goi nay." : "[OK] Da go dong dang ky MCP. Khoi dong lai ChatGPT.");
                    Console.WriteLine("Plugin SketchUp va file chuong trinh duoc giu nguyen.");
                    return 0;
                }
                Console.WriteLine("[OK] CONFIG     /  "+Config);
                Console.WriteLine("Server          "+Target);
                int status = Check(Target,true);
                Console.WriteLine("Mo ChatGPT Desktop > Settings > MCP servers > Restart. Kiem tra bang /mcp.");
                return status;
            default: throw new InvalidDataException("Unknown option.");
        }
    }
}
