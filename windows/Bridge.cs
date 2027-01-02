// Local STDIO MCP adapter & optional stateless Remote MCP gateway for AI Sketch Bridge.
// .NET Framework 4.8. Offline with zero network access when no API token is configured;
// when a token is configured, sends only allowlisted remote tool arguments over HTTPS (TLS 1.2).
// No local listeners, no arbitrary Ruby evaluation, and no local session/model_token sent remotely.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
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
    const string Version = "2.1.0";
    const string DefaultRemoteUrl = "https://mcp.ktsdata.com/mcp";
    const string LocalModelingGuide = "Modeling guide (local): pick the tool by shape, not by habit. Plain rectangular block: create_boxes. Folded, angled, L/U-shaped or chamfered part, frame with openings, arch: create_extrusions with its plan or elevation profile, or extrude_svg with a traced SVG path. Sloped roof or face: plan_hip_roof or create_mesh. Ledge, cornice, handrail: follow_me or plan_molding. Cut-out: boolean_solid. End of a bar, beam, truss member or wall that meets a curved or sloped part: build it a little long, then fit_to_part. Many repeated slats, fins or panels: run_ruby when the user allows it. Doors and windows: place_doors fills the openings of walls with a type from plan_doors; plan_door_window or plan_arch_opening for one read from a detail. Trees and plants: place_entourage. Building from a photo or render: 1) trace the facade, and the plan of every folded or projecting part, as SVG at real scale; 2) list every part with its plan shape (box, folded, angled, sloped, curved), projection or depth and material; 3) show both to the user and wait for approval; 4) build; 5) capture_view from the photo's angle and list what still differs, then fix it; 6) check_model. Keep floors as LVL-xx groups and every part a named, tagged group with an m_* material tag on its innermost group.";
    const string StaticRemoteFallbackInstructions =
        "AI Sketch Bridge provides 22 local SketchUp tools and optional read-only remote planning tools. " +
        "Always start with model_info; tag every created Group/Component, reusing existing tags or calling setup_tags with preset \"ifc_bim\" first if none exist. " +
        "Nest geometry for section hatching: innermost group per material tagged with a tags_summary.material_tags name (m_* convention, e.g. m_brick#1, m_concrete#1), inside an element group (A-WALL, S-SLAB), inside a storey group (LVL-01); intermediate groups stay Untagged. " +
        "Remote tools return data recipes only; apply geometry locally with model_token after SketchUp confirmation.";
    static readonly string[] Protocols = { "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };
    static readonly string[] AllowedRemoteTools = {
        "remote_status", "plan_box", "plan_hip_roof", "plan_opening", "plan_molding",
        "plan_stair", "plan_lathe", "plan_loft", "check_assembly"
    };
    static readonly Regex RemotePlanToolPattern = new Regex(@"^plan_[a-z][a-z0-9_]{1,58}$", RegexOptions.Compiled);
    const int MaxRemoteTools = 32;
    // plan_* names beyond the static allowlist are accepted only from the default host.
    static bool IsAllowedRemoteTool(string name, bool allowPattern) {
        return !String.IsNullOrEmpty(name)
            && !KnownTools.Contains(name, StringComparer.Ordinal)
            && (AllowedRemoteTools.Contains(name, StringComparer.Ordinal) || (allowPattern && RemotePlanToolPattern.IsMatch(name)));
    }
    static bool AllowRemotePattern(RemoteConfig cfg) {
        try { return cfg != null && IsDefaultRemoteHost(new Uri(cfg.Endpoint)); } catch { return false; }
    }
    // A remote call is forwarded only for a name the server advertised (read-only) in its latest tools/list.
    static bool IsAdvertisedRemoteTool(RemoteConfig cfg, string name) {
        foreach (var item in FetchAllowedRemoteTools(cfg)) {
            var toolMap = item as Map;
            if (toolMap != null && String.Equals(Read(toolMap, "name") as string, name, StringComparison.Ordinal)) return true;
        }
        return false;
    }
    static readonly byte[] TokenEntropy = Utf8.GetBytes("AI-Sketch-Bridge.RemoteToken.v1");
    static readonly string RemoteDir = Path.Combine(
        Environment.GetEnvironmentVariable("LOCALAPPDATA")
            ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "AI-Sketch-Bridge");
    static readonly string RemoteConfigFile = Path.Combine(RemoteDir, "remote.json");
    static readonly Regex LocalTokenPattern = new Regex(@"\b[a-f0-9]{32}:[0-9]+\b", RegexOptions.Compiled);
    static readonly HashSet<string> ForbiddenRemoteKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "model_token", "session", "session_id", "session_dir", "local_session"
    };

    sealed class RemoteConfig {
        public string Endpoint;
        public string Token;
        public bool FromEnv;
    }

    static string RemoteProtocolVersion;
    static object[] RemoteToolsCache;
    static bool RemoteToolsCached;
    static int RemoteReqId = 1;

    static Uri ValidateRemoteUrl(string rawUrl) {
        Require(!String.IsNullOrWhiteSpace(rawUrl), "Remote URL must not be empty.");
        Uri uri;
        Require(Uri.TryCreate(rawUrl.Trim(), UriKind.Absolute, out uri)
            && String.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
            && !String.IsNullOrEmpty(uri.Host)
            && String.IsNullOrEmpty(uri.UserInfo),
            "Remote URL must be a valid https:// URL without embedded credentials.");
        return uri;
    }
    static bool IsDefaultRemoteHost(Uri uri) {
        Uri def = new Uri(DefaultRemoteUrl);
        return String.Equals(uri.Host, def.Host, StringComparison.OrdinalIgnoreCase);
    }
    static string ProtectToken(string token) {
        byte[] plain = Utf8.GetBytes(token);
        byte[] cipher = ProtectedData.Protect(plain, TokenEntropy, DataProtectionScope.CurrentUser);
        return Convert.ToBase64String(cipher);
    }
    static string UnprotectToken(string b64) {
        byte[] cipher = Convert.FromBase64String(b64);
        byte[] plain = ProtectedData.Unprotect(cipher, TokenEntropy, DataProtectionScope.CurrentUser);
        return Utf8.GetString(plain);
    }
    static Map ReadRemoteConfigFile() {
        try {
            if (!Directory.Exists(RemoteDir) || !Plain(RemoteDir)) return null;
            if (!File.Exists(RemoteConfigFile) || !Plain(RemoteConfigFile)) return null;
            if (new FileInfo(RemoteConfigFile).Length > 16384) return null;
            return Parse(Utf8.GetString(File.ReadAllBytes(RemoteConfigFile)));
        } catch {
            return null;
        }
    }
    static RemoteConfig ResolveRemoteConfig() {
        if (String.Equals(Environment.GetEnvironmentVariable("AI_SKETCH_OFFLINE_ONLY"), "1", StringComparison.Ordinal)) {
            return null;
        }
        string envToken = Environment.GetEnvironmentVariable("AI_SKETCH_REMOTE_TOKEN");
        string envUrl = Environment.GetEnvironmentVariable("AI_SKETCH_REMOTE_URL");
        Map stored = ReadRemoteConfigFile();

        string token = null;
        bool fromEnv = false;
        if (!String.IsNullOrWhiteSpace(envToken)) {
            token = envToken.Trim();
            fromEnv = true;
        } else {
            string encrypted = Read(stored, "token_dpapi") as string;
            if (!String.IsNullOrWhiteSpace(encrypted)) {
                try { token = UnprotectToken(encrypted).Trim(); }
                catch { token = null; }
            }
        }
        if (String.IsNullOrWhiteSpace(token)) return null;

        bool urlFromEnv = !String.IsNullOrWhiteSpace(envUrl);
        string rawEndpoint = urlFromEnv
            ? envUrl.Trim()
            : (Read(stored, "endpoint") as string ?? DefaultRemoteUrl);
        Uri uri;
        try { uri = ValidateRemoteUrl(rawEndpoint); }
        catch { return null; }

        if (!IsDefaultRemoteHost(uri)) {
            if (urlFromEnv) {
                bool envApproved = String.Equals(
                    Environment.GetEnvironmentVariable("AI_SKETCH_ALLOW_CUSTOM_HOST"), "1", StringComparison.Ordinal);
                if (!envApproved || !fromEnv) return null;
            } else {
                if (!Object.Equals(Read(stored, "approved_custom_host"), true)) return null;
            }
        }

        return new RemoteConfig { Endpoint = uri.AbsoluteUri, Token = token, FromEnv = fromEnv };
    }
    static void RejectLocalSecrets(object node) {
        var map = node as Map;
        if (map != null) {
            foreach (var kv in map) {
                Require(!ForbiddenRemoteKeys.Contains(kv.Key),
                    "Remote tools must not receive model_token or local session info.");
                RejectLocalSecrets(kv.Value);
            }
            return;
        }
        var arr = node as object[];
        if (arr != null) {
            foreach (var item in arr) RejectLocalSecrets(item);
            return;
        }
        var str = node as string;
        if (str != null) {
            Require(!LocalTokenPattern.IsMatch(str)
                && str.IndexOf(".ai_sketch_bridge", StringComparison.OrdinalIgnoreCase) < 0,
                "Remote tools must not receive model_token or local session info.");
        }
    }
    static Map RemoteRpc(RemoteConfig cfg, string method, object parameters, int timeoutMs) {
        Require(cfg != null && !String.IsNullOrWhiteSpace(cfg.Token), "Remote MCP token is not configured.");
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;

        var req = (HttpWebRequest)WebRequest.Create(cfg.Endpoint);
        req.Method = "POST";
        req.UserAgent = Name + "/" + Version;
        req.ContentType = "application/json";
        req.Accept = "application/json, text/event-stream";
        req.AllowAutoRedirect = false;
        req.Timeout = timeoutMs;
        req.ReadWriteTimeout = timeoutMs;
        req.Headers["Authorization"] = "Bearer " + cfg.Token;
        if (!String.IsNullOrEmpty(RemoteProtocolVersion)) {
            req.Headers["MCP-Protocol-Version"] = RemoteProtocolVersion;
        }

        int reqId = Interlocked.Increment(ref RemoteReqId);
        byte[] body = Utf8.GetBytes(Json.Serialize(new {
            jsonrpc = "2.0",
            id = reqId,
            method = method,
            @params = parameters ?? new Map()
        }));
        req.ContentLength = body.Length;

        try {
            using (var reqStream = req.GetRequestStream()) {
                reqStream.Write(body, 0, body.Length);
            }
            using (var resp = (HttpWebResponse)req.GetResponse()) {
                string ct = resp.ContentType ?? "";
                if (ct.IndexOf("application/json", StringComparison.OrdinalIgnoreCase) < 0) {
                    throw new InvalidDataException("Remote MCP returned unsupported content type (expected application/json).");
                }
                string raw;
                using (var stream = resp.GetResponseStream())
                using (var ms = new MemoryStream()) {
                    byte[] buf = new byte[8192];
                    int total = 0;
                    int n;
                    while (stream != null && (n = stream.Read(buf, 0, buf.Length)) > 0) {
                        total += n;
                        Require(total <= 1048576, "Remote MCP response exceeds 1 MiB.");
                        ms.Write(buf, 0, n);
                    }
                    raw = Utf8.GetString(ms.ToArray());
                }
                Map envelope = Parse(raw);
                Require(envelope != null, "Invalid JSON-RPC response from Remote MCP.");
                var errObj = Read(envelope, "error") as Map;
                if (errObj != null) {
                    string errMsg = Read(errObj, "message") as string ?? "Remote MCP returned an error.";
                    throw new InvalidDataException("Remote MCP error: " + errMsg);
                }
                var result = Read(envelope, "result") as Map;
                Require(result != null, "Missing result in Remote MCP response.");
                return result;
            }
        } catch (WebException ex) {
            if (ex.Status == WebExceptionStatus.Timeout) {
                throw new TimeoutException("Remote MCP request timed out. Local SketchUp tools remain available.");
            }
            var httpResp = ex.Response as HttpWebResponse;
            if (httpResp != null) {
                int code = (int)httpResp.StatusCode;
                string errDetail = null;
                try {
                    using (var es = httpResp.GetResponseStream()) {
                        if (es != null) {
                            byte[] eb = new byte[4096];
                            int en = es.Read(eb, 0, eb.Length);
                            if (en > 0) {
                                Map errJson = Parse(Utf8.GetString(eb, 0, en));
                                errDetail = Read(errJson, "error") as string;
                            }
                        }
                    }
                } catch {}
                try { httpResp.Close(); } catch {}
                if (code == 401 || code == 403) {
                    string reason = !String.IsNullOrWhiteSpace(errDetail) ? errDetail : "API token is invalid or revoked.";
                    throw new InvalidDataException("Remote MCP authentication failed (HTTP " + code + "): " + reason);
                }
                if (code == 429) {
                    throw new IOException("Remote MCP rate limit exceeded (HTTP 429). Please retry later.");
                }
                if (code == 400 || code == 406) {
                    throw new InvalidDataException("Remote MCP protocol/bridge compatibility error (HTTP " + code + ").");
                }
                if (code == 413) {
                    throw new InvalidDataException("Remote MCP payload too large (HTTP 413). Split the request into smaller parts.");
                }
                if (code >= 500 && code <= 599) {
                    throw new IOException("Remote MCP server unavailable (HTTP " + code + "). Local SketchUp tools remain available.");
                }
                throw new IOException("Remote MCP HTTP error (" + code + "). Local SketchUp tools remain available.");
            }
            throw new IOException("Remote MCP unreachable. Local SketchUp tools remain available.");
        }
    }
    static void RemoteNotifyInitialized(RemoteConfig cfg, int timeoutMs) {
        try {
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            var req = (HttpWebRequest)WebRequest.Create(cfg.Endpoint);
            req.Method = "POST";
        req.UserAgent = Name + "/" + Version;
            req.ContentType = "application/json";
            req.Accept = "application/json, text/event-stream";
            req.AllowAutoRedirect = false;
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.Headers["Authorization"] = "Bearer " + cfg.Token;
            if (!String.IsNullOrEmpty(RemoteProtocolVersion)) {
                req.Headers["MCP-Protocol-Version"] = RemoteProtocolVersion;
            }
            byte[] body = Utf8.GetBytes("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}");
            req.ContentLength = body.Length;
            using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
            using (var resp = (HttpWebResponse)req.GetResponse()) { /* 200/202/204 empty body */ }
        } catch {}
    }
    static string RemoteInitialize(RemoteConfig cfg, string clientProtocol, int timeoutMs) {
        try {
            Map res = RemoteRpc(cfg, "initialize", new {
                protocolVersion = clientProtocol,
                capabilities = new Map(),
                clientInfo = new { name = Name, version = Version }
            }, timeoutMs);
            string negotiated = Read(res, "protocolVersion") as string;
            if (!String.IsNullOrWhiteSpace(negotiated)) {
                RemoteProtocolVersion = negotiated.Trim();
            } else {
                RemoteProtocolVersion = clientProtocol;
            }
            RemoteNotifyInitialized(cfg, Math.Min(timeoutMs, 1500));
            string instr = Read(res, "instructions") as string;
            return !String.IsNullOrWhiteSpace(instr) ? instr.Trim() : StaticRemoteFallbackInstructions;
        } catch {
            RemoteProtocolVersion = null;
            return StaticRemoteFallbackInstructions;
        }
    }
    // Remote planners use draft-07 tuple "items" arrays and "$ref" pointers; ChatGPT and Gemini-based
    // apps silently drop tools whose schema has them. Rewrite into the plain subset every client accepts.
    internal static Map PortableSchema(object schema) {
        var root = schema as Map;
        if (root == null) return new Map { { "type", "object" }, { "properties", new Map() } };
        var result = PortableWalk(root, root, 0, new List<string>(), false) as Map ?? new Map();
        if (!result.ContainsKey("type")) result["type"] = "object";
        return result;
    }
    static object PortableLookup(Map root, string reference) {
        if (reference == null || !reference.StartsWith("#")) return null;
        object node = root;
        foreach (var raw in reference.Substring(1).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries)) {
            string key = raw.Replace("~1", "/").Replace("~0", "~");
            var m = node as Map;
            var a = node as object[];
            int idx;
            if (m != null && m.ContainsKey(key)) node = m[key];
            else if (a != null && Int32.TryParse(key, out idx) && idx >= 0 && idx < a.Length) node = a[idx];
            else return null;
        }
        return node as Map;
    }
    static object PortableWalk(Map root, object node, int depth, List<string> refs, bool props) {
        var arr = node as object[];
        if (arr != null) return arr.Select(v => PortableWalk(root, v, depth + 1, refs, false)).ToArray();
        var map = node as Map;
        if (map == null) return node;
        if (depth > 64) return new Map();
        if (props) {
            var named = new Map();
            foreach (var kv in map) named[kv.Key] = PortableWalk(root, kv.Value, depth + 1, refs, false);
            return named;
        }
        var reference = map.ContainsKey("$ref") ? map["$ref"] as string : null;
        if (reference != null) {
            var target = refs.Contains(reference) ? null : PortableLookup(root, reference) as Map;
            var merged = target != null ? new Map(target) : new Map();
            foreach (var kv in map) if (kv.Key != "$ref") merged[kv.Key] = kv.Value;
            return PortableWalk(root, merged, depth + 1, new List<string>(refs) { reference }, false);
        }
        var output = new Map();
        foreach (var kv in map) {
            if (kv.Key == "$schema" || kv.Key == "definitions" || kv.Key == "$defs") continue;
            output[kv.Key] = PortableWalk(root, kv.Value, depth + 1, refs, kv.Key == "properties" || kv.Key == "patternProperties");
        }
        var parts = output.ContainsKey("items") ? output["items"] as object[] : null;
        if (parts != null) {
            int n = parts.Length;
            bool same = parts.All(p => Json.Serialize(p) == Json.Serialize(parts[0]));
            output["items"] = n == 0 ? new Map() : same ? parts[0] : new Map { { "anyOf", parts } };
            if (!output.ContainsKey("minItems")) output["minItems"] = n;
            if (!output.ContainsKey("maxItems") && Object.Equals(Read(output, "additionalItems"), false)) output["maxItems"] = n;
            output.Remove("additionalItems");
        }
        foreach (var pair in new[] { new[] { "exclusiveMinimum", "minimum" }, new[] { "exclusiveMaximum", "maximum" } }) {
            object v;
            if (output.TryGetValue(pair[0], out v) && v != null && !(v is bool) && (v is int || v is long || v is decimal || v is double)) {
                if (!output.ContainsKey(pair[1])) output[pair[1]] = v;
                output.Remove(pair[0]);
            }
        }
        if (output.ContainsKey("const")) {
            output["enum"] = new object[] { output["const"] };
            output.Remove("const");
        }
        return output;
    }
    static object[] FetchAllowedRemoteTools(RemoteConfig cfg) {
        if (RemoteToolsCached) return RemoteToolsCache ?? new object[0];
        try {
            Map res = RemoteRpc(cfg, "tools/list", new Map(), 5000);
            var rawTools = Read(res, "tools") as object[];
            var filtered = new List<object>();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            bool allowPattern = AllowRemotePattern(cfg);
            if (rawTools != null) {
                foreach (var item in rawTools) {
                    if (filtered.Count >= MaxRemoteTools) break;
                    var toolMap = item as Map;
                    if (toolMap == null) continue;
                    string toolName = Read(toolMap, "name") as string;
                    if (String.IsNullOrEmpty(toolName)) continue;
                    if (!IsAllowedRemoteTool(toolName, allowPattern)) continue;
                    var annotations = Read(toolMap, "annotations") as Map;
                    if (!Object.Equals(Read(annotations, "readOnlyHint"), true)) continue;
                    if (!seen.Add(toolName)) continue;
                    var portable = new Map(toolMap);
                    portable["inputSchema"] = PortableSchema(Read(toolMap, "inputSchema"));
                    filtered.Add(portable);
                }
            }
            RemoteToolsCache = filtered.ToArray();
            RemoteToolsCached = true;
            return RemoteToolsCache;
        } catch {
            return new object[0];
        }
    }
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
    static void ValidateToken(Map args, string session) {
        var t = Read(args, "model_token") as string;
        Require(t != null && Regex.IsMatch(t, @"\A[a-f0-9]{32}:[0-9]+\z") &&
                t.StartsWith(Path.GetFileName(session) + ":", StringComparison.Ordinal),
                "Call model_info for the active SketchUp session first.");
    }
    static void ValidateBoxes(Map args, string session) {
        ValidateToken(args, session);
        var boxes = Read(args, "boxes") as object[];
        Require(boxes != null && boxes.Length >= 1 && boxes.Length <= 64, "Provide 1 to 64 boxes and the current model_token.");
        foreach (var item in boxes) {
            var b = item as Map;
            string label = Read(b, "name") as string;
            Require(label != null && label.Trim().Length > 0 && label.Length <= 64 && !label.Any(Char.IsControl),
                "Use a visible box name of 1 to 64 characters and two vectors.");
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
    static readonly string[] KnownTools = {
        "model_info", "list_materials", "list_entities", "inspect_entities", "capture_view",
        "list_extensions", "select_entities", "read_drawing", "check_clashes", "check_model",
        "create_boxes", "create_extrusions", "create_walls", "create_finishes", "hide_seams", "edit_openings", "fit_to_part", "place_doors", "create_mesh", "create_curves", "follow_me", "boolean_solid",
        "apply_materials", "group_entities", "transform_entities", "clone_entities",
        "delete_entities", "place_component", "create_section", "create_scene_set", "create_build_scenes", "update_section", "create_key_board",
        "place_entourage", "extrude_svg", "find_objects", "place_objects", "annotate_plans", "cover_doors", "crop_image", "read_plan2d", "edit_plan2d", "read_project", "save_project", "run_ruby"
    };
    static readonly string[] SaveProjectKeys = { "model_token", "record", "base_revision", "image_paths", "locked_sizes", "request_id" };
    const int MaxLockedSizes = 64;
    static readonly Regex RequestIdPattern = new Regex(@"\A[0-9a-f]{32}\z");
    const string RequestIdHelp = "Optional. Only to send again a request that timed out: pass the request id named in the error. SketchUp then returns the old receipt instead of building it a second time.";
    const string ReceiptIdHelp = "receipt_id: the request id named in a timeout error; the answer's receipt says whether that edit was committed (with created_ids), rolled_back, still started, waiting_for_user (a Yes/No box is open in SketchUp), or not_found (it never reached SketchUp and built nothing).";
    static string EditTimeoutMessage(string requestId, int seconds) {
        return "SketchUp did not answer within " + seconds + " s. Request id: " + requestId + ". Usually this is not a failure: a Yes/No box is open in SketchUp and still works, so ask the user to answer it. Do not send this command again. " +
            "Call model_info with receipt_id \"" + requestId + "\": committed means it was built (continue from created_ids), " +
            "rolled_back means nothing was built, started means it is still running (wait and look again), waiting_for_user means a Yes/No box is open in SketchUp (ask the user to answer it; it does not expire), " +
            "not_found means it never reached SketchUp. To resend anyway, pass request_id \"" + requestId + "\" so it cannot be built twice.";
    }
    static bool IsNumber(object v) { return v is int || v is long || v is decimal || v is double; }
    // Shape of locked_sizes, the same rules as the other bridges. Returns an error message or null.
    static string LockedSizesError(object value) {
        var list = value as System.Collections.IList;
        if (list == null || list.Count > MaxLockedSizes) return "locked_sizes must be a list of at most " + MaxLockedSizes + " sizes.";
        var seen = new HashSet<string>();
        foreach (object item in list) {
            var t = item as Map;
            if (t == null) return "Each locked size must be an object.";
            foreach (string k in t.Keys) if (Array.IndexOf(new[]{"target","axis","value_mm","tolerance_mm","source"}, k) < 0) return "Unknown locked size field: " + k;
            string target = Read(t, "target") as string;
            if (string.IsNullOrWhiteSpace(target) || target.Length > 128 || target.Any(c => c < ' ')) return "target must be a part name or persistent id of up to 128 characters.";
            string axis = Read(t, "axis") as string;
            if (axis != "x" && axis != "y" && axis != "z") return "axis must be x, y or z.";
            object v = Read(t, "value_mm");
            double vd = IsNumber(v) ? Convert.ToDouble(v, System.Globalization.CultureInfo.InvariantCulture) : double.NaN;
            if (!(vd > 0 && vd <= 1000000)) return "value_mm must be a size above 0 and up to 1000000 mm.";
            object tol = Read(t, "tolerance_mm");
            double td = IsNumber(tol) ? Convert.ToDouble(tol, System.Globalization.CultureInfo.InvariantCulture) : double.NaN;
            if (!(td >= 0 && td <= 1000)) return "tolerance_mm must be from 0 to 1000 mm.";
            string source = Read(t, "source") as string;
            if (string.IsNullOrWhiteSpace(source) || source.Length > 300) return "source must say where the size came from (up to 300 characters).";
            string key = target.Trim() + ":" + axis;
            if (!seen.Add(key)) return key + " is listed twice.";
        }
        return null;
    }
    const int MaxProjectRecordBytes = 65536;
    static readonly System.Text.RegularExpressions.Regex CropImagePattern = new System.Text.RegularExpressions.Regex(@"\.(png|jpe?g|bmp|tiff?|webp)$", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    static readonly System.Text.RegularExpressions.Regex ProjectImagePattern = new System.Text.RegularExpressions.Regex(@"\.(png|jpe?g|webp|pdf)$", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    static readonly string[] CoverKeys = { "id", "how", "name", "kind", "width_mm", "height_mm", "opening_shape", "type", "options" };
    static readonly string[] ReadDrawingKeys = { "path", "mode", "region", "origin_mm", "layers", "types", "expand_blocks", "limit", "layer_roles", "storey" };
    static Map Call(string tool, Map args) {
        bool readOnly = tool == "model_info" || tool == "list_materials" || tool == "list_entities"
            || tool == "inspect_entities" || tool == "capture_view"
            || tool == "list_extensions" || tool == "select_entities" || tool == "find_objects" || tool == "cover_doors" || tool == "read_plan2d" || tool == "read_drawing" || tool == "check_clashes" || tool == "check_model" || tool == "read_project" || tool == "crop_image";
        bool edit = tool == "create_boxes" || tool == "create_extrusions" || tool == "create_walls" || tool == "create_finishes" || tool == "hide_seams" || tool == "edit_openings" || tool == "fit_to_part" || tool == "place_doors" || tool == "create_mesh"
            || tool == "create_curves" || tool == "follow_me" || tool == "boolean_solid" || tool == "apply_materials"
            || tool == "group_entities" || tool == "transform_entities" || tool == "clone_entities"
            || tool == "delete_entities" || tool == "place_component"
            || tool == "create_section" || tool == "update_section" || tool == "create_scene_set" || tool == "create_build_scenes" || tool == "create_key_board"
            || tool == "place_entourage" || tool == "place_objects" || tool == "annotate_plans" || tool == "run_ruby" || tool == "extrude_svg" || tool == "edit_plan2d" || tool == "save_project";
        Require(readOnly || edit, "Unknown tool.");
        Require(args != null, "Invalid tool arguments.");
        if (tool == "list_materials" || tool == "list_extensions" || tool == "read_project") Require(args.Count == 0, "Invalid tool arguments.");
        if (tool == "read_plan2d") {
            Require(args.Keys.All(k => k == "storey"), "Invalid tool arguments.");
            if (args.ContainsKey("storey")) Require(Read(args, "storey") is int && (int)args["storey"] >= 1 && (int)args["storey"] <= 60, "Invalid tool arguments.");
        }
        if (tool == "model_info") {
            foreach (string key in args.Keys) Require(key == "receipt_id", "Unknown model_info argument: " + key);
            if (args.ContainsKey("receipt_id")) Require(Read(args, "receipt_id") is string && RequestIdPattern.IsMatch((string)args["receipt_id"]), "receipt_id must be 32 lowercase hex characters.");
        }
        if (edit && args.ContainsKey("request_id")) Require(Read(args, "request_id") is string && RequestIdPattern.IsMatch((string)args["request_id"]), "request_id must be 32 lowercase hex characters, as named in the timeout error.");
        string session = LiveSession();
        Map meta = SessionMeta(session);
        var supported = Read(meta, "tools") as object[];
        if (supported != null && !supported.Any(t => String.Equals(t as string, tool, StringComparison.Ordinal))) {
            throw new InvalidDataException(UnsupportedToolMessage(tool, Read(meta, "extension_version") as string));
        }
        int seconds = (tool == "create_section" || tool == "create_scene_set" || tool == "create_build_scenes" || tool == "update_section" || tool == "run_ruby" || tool == "edit_plan2d" || tool == "read_drawing") ? 120 : (tool == "save_project" || tool == "place_doors" || tool == "place_objects" || tool == "annotate_plans") ? 90 : (tool == "read_project" || tool == "read_plan2d") ? 30 : (tool == "crop_image" || tool == "cover_doors" || tool == "find_objects") ? 60 : edit ? 45 : ((tool == "check_clashes" || tool == "check_model") ? 40 : (tool == "capture_view" && args.ContainsKey("views") ? 60 : tool == "capture_view" || tool == "inspect_entities" ? 15 : 8));
        var payload = new Map { { "tool", tool } };
        if (readOnly) {
            if (tool == "model_info") {
                if (args.ContainsKey("receipt_id")) payload["receipt_id"] = args["receipt_id"];
            } else if (tool == "list_entities") {
                if (args.ContainsKey("limit")) payload["limit"] = args["limit"];
                if (args.ContainsKey("name_contains")) payload["name_contains"] = args["name_contains"];
                if (args.ContainsKey("only_selected")) payload["only_selected"] = args["only_selected"];
            } else if (tool == "check_clashes") {
                foreach (var k in new[]{"target_ids","tolerance_mm","limit"}) if (args.ContainsKey(k)) payload[k] = args[k];
            } else if (tool == "check_model") {
                if (args.ContainsKey("limit")) payload["limit"] = args["limit"];
            } else if (tool == "inspect_entities") {
                if (args.ContainsKey("target_ids")) payload["target_ids"] = args["target_ids"];
            } else if (tool == "capture_view") {
                if (args.ContainsKey("filename")) payload["filename"] = args["filename"];
                if (args.ContainsKey("width")) payload["width"] = args["width"];
                if (args.ContainsKey("height")) payload["height"] = args["height"];
                if (args.ContainsKey("zoom_to_ids")) payload["zoom_to_ids"] = args["zoom_to_ids"];
                if (args.ContainsKey("views")) payload["views"] = args["views"];
            } else if (tool == "read_plan2d") {
                if (args.ContainsKey("storey")) payload["storey"] = args["storey"];
            } else if (tool == "read_drawing") {
                string path = Read(args, "path") as string;
                Require(!String.IsNullOrWhiteSpace(path) && path.Length <= 1024, "Provide path: the full path of a .dxf or .dwg file.");
                Require(path.Trim().EndsWith(".dxf", StringComparison.OrdinalIgnoreCase) || path.Trim().EndsWith(".dwg", StringComparison.OrdinalIgnoreCase), "Only .dxf and .dwg files can be read.");
                foreach (string key in args.Keys) Require(Array.IndexOf(ReadDrawingKeys, key) >= 0, "Unknown read_drawing argument: " + key);
                foreach (string key in ReadDrawingKeys) if (args.ContainsKey(key)) payload[key] = args[key];
            } else if (tool == "find_objects") {
                foreach (string key in new[]{"kind","text","files","limit"}) if (args.ContainsKey(key)) payload[key] = args[key];
            } else if (tool == "cover_doors") {
                foreach (string key in args.Keys) Require(key == "covers", "Unknown cover_doors argument: " + key);
                if (args.ContainsKey("covers")) {
                    var covers = Read(args, "covers") as System.Collections.IList;
                    Require(covers != null && covers.Count >= 1 && covers.Count <= 60, "covers must list 1 to 60 doors.");
                    foreach (object row in covers) {
                        var cover = row as Map;
                        Require(cover != null && Read(cover, "id") is string && ((Read(cover, "how") as string) == "standard" || (Read(cover, "how") as string) == "keep"), "Every cover needs id and how: \"standard\" or \"keep\".");
                        foreach (string field in cover.Keys) Require(Array.IndexOf(CoverKeys, field) >= 0, "Unknown field of a cover: " + field);
                    }
                    payload["covers"] = covers;
                }
            } else if (tool == "crop_image") {
                foreach (string key in args.Keys) Require(key == "path" || key == "region", "Unknown crop_image argument: " + key);
                string p = Read(args, "path") as string;
                Require(!string.IsNullOrWhiteSpace(p) && p.Length <= 1024 && !p.Any(c => c < ' '), "Provide path: the full path of an image file.");
                Require(CropImagePattern.IsMatch(p.Trim()), "Only png, jpg, jpeg, bmp, tif and webp images can be cropped.");
                payload["path"] = p;
                if (args.ContainsKey("region")) {
                    var r = Read(args, "region") as System.Collections.IList;
                    Require(r != null && r.Count == 4, "region must be [left, top, right, bottom], each a share from 0 to 1.");
                    var v = new double[4];
                    for (int i = 0; i < 4; i++) {
                        object item = r[i];
                        Require(item is int || item is long || item is decimal || item is double, "region must be [left, top, right, bottom], each a share from 0 to 1.");
                        v[i] = Convert.ToDouble(item, System.Globalization.CultureInfo.InvariantCulture);
                        Require(v[i] >= 0 && v[i] <= 1, "region must be [left, top, right, bottom], each a share from 0 to 1.");
                    }
                    Require(v[2] > v[0] && v[3] > v[1], "region right must be greater than left, and bottom greater than top.");
                    payload["region"] = r;
                }
            } else if (tool == "select_entities") {
                if (args.ContainsKey("clear")) payload["clear"] = args["clear"];
                if (args.ContainsKey("target_ids")) payload["target_ids"] = args["target_ids"];
                if (args.ContainsKey("target_names")) payload["target_names"] = args["target_names"];
            }
        }
        string fileId = Guid.NewGuid().ToString("N");
        string requestId = null;
        if(edit) {
            ValidateToken(args, session);
            payload["model_token"] = args["model_token"];
            requestId = args.ContainsKey("request_id") ? (string)args["request_id"] : fileId;
            payload["request_id"] = requestId;
            if(args.ContainsKey("parent_group")) payload["parent_group"] = args["parent_group"];
            if(args.ContainsKey("parent_path")) payload["parent_path"] = args["parent_path"];
            if(tool == "create_boxes") {
                ValidateBoxes(args, session);
                payload["boxes"] = args["boxes"];
            } else if(tool == "create_extrusions") {
                Require(Read(args, "profiles") is object[], "Provide model_token and profiles.");
                payload["profiles"] = args["profiles"];
            } else if(tool == "create_mesh") {
                Require(Read(args, "meshes") is object[], "Provide model_token and meshes.");
                payload["meshes"] = args["meshes"];
            } else if(tool == "create_curves") {
                Require(Read(args, "curves") is object[], "Provide model_token and curves.");
                payload["curves"] = args["curves"];
            } else if(tool == "follow_me") {
                Require(Read(args, "sweeps") is object[], "Provide model_token and sweeps.");
                payload["sweeps"] = args["sweeps"];
            } else if(tool == "boolean_solid") {
                Require(Read(args, "operations") is object[], "Provide model_token and operations.");
                payload["operations"] = args["operations"];
            } else if(tool == "apply_materials") {
                Require(Read(args, "assignments") is object[], "Provide model_token and assignments.");
                payload["assignments"] = args["assignments"];
            } else if(tool == "group_entities") {
                Require(Read(args, "group_name") is string && (Read(args, "target_ids") is object[] || Read(args, "target_names") is object[]),
                    "Provide model_token, group_name, and target_ids or target_names.");
                payload["group_name"] = args["group_name"];
                if(args.ContainsKey("target_ids")) payload["target_ids"] = args["target_ids"];
                if(args.ContainsKey("target_names")) payload["target_names"] = args["target_names"];
                if(args.ContainsKey("tag")) payload["tag"] = args["tag"];
                if(args.ContainsKey("as_component")) payload["as_component"] = args["as_component"];
            } else if(tool == "transform_entities") {
                Require(Read(args, "operations") is object[], "Provide model_token and operations.");
                payload["operations"] = args["operations"];
            } else if(tool == "clone_entities") {
                Require(Read(args, "clones") is object[], "Provide model_token and clones.");
                payload["clones"] = args["clones"];
            } else if(tool == "create_walls") {
                object[] houseParts = Read(args, "parts") as object[];
                Require(houseParts != null && houseParts.Length >= 1 && houseParts.Length <= 400 && Read(args, "storeys") is object[], "Provide model_token, parts (1 to 400) and storeys.");
                foreach (string key in new[] { "parts", "storeys", "defaults", "origin_mm", "wall_tag", "column_tag", "beam_tag", "slab_tag", "wall_material", "column_material", "beam_material", "slab_material", "fit", "slab_joint", "blinding", "lintels" })
                    if (args.ContainsKey(key)) payload[key] = args[key];
            } else if(tool == "create_finishes") {
                Require(new[] { "rooms", "faces" }.Any(k => Read(args, k) is object[] && ((object[])args[k]).Length > 0), "Provide model_token and rooms or faces.");
                foreach (string key in new[] { "house", "rooms", "faces" }) if (args.ContainsKey(key)) payload[key] = args[key];
            } else if(tool == "hide_seams") {
                if (args.ContainsKey("show")) payload["show"] = args["show"];
            } else if(tool == "edit_plan2d") {
                string[] planLists = { "storeys", "grids", "underlays", "add", "change", "remove" };
                Require(planLists.Any(k => Read(args, k) is object[] && ((object[])args[k]).Length > 0), "Give at least one of storeys, grids, underlays, add, change, remove.");
                foreach (string key in planLists) if (args.ContainsKey(key)) payload[key] = args[key];
                if (args.ContainsKey("note")) payload["note"] = args["note"];
            } else if(tool == "edit_openings") {
                Require(Read(args, "wall_id") is string && Read(args, "changes") is object[], "Provide model_token, wall_id and changes.");
                payload["wall_id"] = args["wall_id"];
                payload["changes"] = args["changes"];
            } else if(tool == "fit_to_part") {
                object[] fits = Read(args, "fits") as object[];
                Require(fits != null && fits.Length >= 1 && fits.Length <= 64, "Provide model_token and fits (1 to 64).");
                payload["fits"] = fits;
            } else if(tool == "place_doors") {
                Require(Read(args, "wall_ids") is object[] || Read(args, "door_ids") is object[] || Read(args, "openings") is object[] || Object.Equals(Read(args, "selection"), true) || Object.Equals(Read(args, "all"), true),
                    "Say which openings: wall_ids, openings, door_ids, selection: true or all: true.");
                foreach (string key in new[] { "wall_ids", "door_ids", "openings", "selection", "all", "door_type", "window_type", "type", "hinge", "swing", "open_deg", "flip", "opening_shape", "width_mm", "height_mm", "sill_mm", "options", "tag_map", "dry_run" })
                    if (args.ContainsKey(key)) payload[key] = args[key];
            } else if(tool == "delete_entities") {
                Require(Read(args, "target_ids") is object[] || Read(args, "target_names") is object[],
                    "Provide target_ids or target_names.");
                if(args.ContainsKey("target_ids")) payload["target_ids"] = args["target_ids"];
                if(args.ContainsKey("target_names")) payload["target_names"] = args["target_names"];
            } else if(tool == "place_component") {
                Require(Read(args, "placements") is object[], "Provide model_token and placements.");
                payload["placements"] = args["placements"];
            } else if(tool == "annotate_plans") {
                foreach (string key in new[]{"house","plans","grids","sides","scale","cut_height_mm","zero_mm"}) if (args.ContainsKey(key)) payload[key] = args[key];
            } else if(tool == "place_objects") {
                var objects = Read(args, "objects") as System.Collections.IList;
                Require(objects != null && objects.Count > 0, "Provide model_token and objects.");
                foreach (string key in new[]{"house","objects"}) if (args.ContainsKey(key)) payload[key] = args[key];
            } else if(tool == "create_scene_set") {
                foreach (string key in new[]{"house","storeys","elevations","views","roof","hide_tags_2d","hide_tags_3d","sections","cut_height_mm","scale","cut_line_mm","fill","flat_look"})
                    if (args.ContainsKey(key)) payload[key] = args[key];
            } else if(tool == "create_build_scenes") {
                foreach (string key in new[]{"steps","parts","colors"}) if (args.ContainsKey(key)) payload[key] = args[key];
            } else if(tool == "create_section") {
                string kind = Read(args, "kind") as string;
                Require(Read(args, "name") is string && (kind == "plan" || kind == "section"), "Provide model_token, name and kind (plan or section).");
                foreach (var k in new[]{"name","kind","elevation_mm","cut_height_mm","line_mm","look","hide_tags","faces","fill","crop_mm","scale","cut_line_mm","rotate_deg","scene","extra_scenes"}) if(args.ContainsKey(k)) payload[k] = args[k];
            } else if(tool == "update_section") {
                Require(Read(args, "name") is string || Read(args, "section_id") is string, "Provide model_token and name or section_id.");
                foreach (var k in new[]{"name","section_id","fill","hatch_overrides","scale","cut_line_mm","crop_mm","rotate_deg","show_in_scenes"}) if(args.ContainsKey(k)) payload[k] = args[k];
            } else if(tool == "create_key_board") {
                foreach (var k in new[]{"prefixes","swatch_mm","text_height_mm","origin_mm"}) if(args.ContainsKey(k)) payload[k] = args[k];
            } else if(tool == "place_entourage") {
                Require(Read(args, "placements") is System.Collections.IList, "Provide model_token and placements.");
                payload["placements"] = args["placements"];
            } else if(tool == "extrude_svg") {
                Require(Read(args, "paths") is System.Collections.IList, "Provide model_token and paths.");
                foreach (var k in new[]{"view","mm_per_unit","origin_mm","rotate_z_deg","baseline_y","group","paths"}) if(args.ContainsKey(k)) payload[k] = args[k];
            } else if(tool == "save_project") {
                foreach (string key in args.Keys) Require(Array.IndexOf(SaveProjectKeys, key) >= 0, "Unknown save_project argument: " + key);
                var record = Read(args, "record") as Map;
                Require(record != null, "record must be a JSON object.");
                int recordBytes = Utf8.GetByteCount(Json.Serialize(record));
                Require(recordBytes <= MaxProjectRecordBytes, "record is " + recordBytes + " bytes; the limit is " + MaxProjectRecordBytes + " bytes.");
                payload["record"] = record;
                if (args.ContainsKey("base_revision")) {
                    object rev = args["base_revision"];
                    Require((rev is int && (int)rev >= 0) || (rev is long && (long)rev >= 0), "base_revision must be a whole number of 0 or more.");
                    payload["base_revision"] = rev;
                }
                if (args.ContainsKey("image_paths")) {
                    var list = Read(args, "image_paths") as System.Collections.IList;
                    Require(list != null && list.Count >= 1 && list.Count <= 8, "image_paths must list 1 to 8 files.");
                    foreach (object item in list) {
                        string p = item as string;
                        Require(!string.IsNullOrWhiteSpace(p) && p.Length <= 1024 && !p.Any(c => c < ' '), "Each image path must be a file path of up to 1024 characters.");
                        Require(ProjectImagePattern.IsMatch(p.Trim()), "Only png, jpg, jpeg, webp and pdf files can be kept: " + Path.GetFileName(p.Trim()));
                    }
                    payload["image_paths"] = list;
                }
                if (args.ContainsKey("locked_sizes")) {
                    string problem = LockedSizesError(args["locked_sizes"]);
                    Require(problem == null, problem);
                    payload["locked_sizes"] = args["locked_sizes"];
                }
            } else if(tool == "run_ruby") {
                string code = Read(args, "code") as string;
                Require(!string.IsNullOrEmpty(code) && code.Length <= 30000, "Provide model_token and code (up to 30000 characters).");
                payload["code"] = code;
                if(Read(args, "purpose") is string) payload["purpose"] = args["purpose"];
            }
        }
        string prefix = Path.Combine(session, fileId);
        string tmp = prefix+".sending", req = prefix+".request", res = prefix+".response";
        var clock = Stopwatch.StartNew();
        payload["deadline"] = (DateTime.UtcNow - new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalSeconds + seconds;
        byte[] data = Utf8.GetBytes(Json.Serialize(payload));
        Require(data.Length <= 131072, "Request exceeds 128 KiB.");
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
                    if(tool == "model_info") Require(Read(result,"title") is string && Read(result,"selected_count") is int,
                        "Missing model title or selected_count.");
                    return result;
                }
                Thread.Sleep(75);
            }
            throw new TimeoutException(edit ? EditTimeoutMessage(requestId, seconds) :
                "No reply in 8 seconds. Close dialogs in SketchUp and check Start bridge.");
        } catch(UnauthorizedAccessException) {
            throw new IOException("Cannot access the bridge session. Run under the same Windows account as SketchUp with access to .ai_sketch_bridge.");
        } finally {
            RemoveOwnFile(tmp); RemoveOwnFile(req); RemoveOwnFile(res);
        }
    }
    // Every editing tool takes an optional request_id; model_info takes receipt_id.
    static object[] Catalog() {
        var tools = new List<object>();
        foreach (object t in BaseCatalog()) {
            var m = Parse(Json.Serialize(t));
            string name = Read(m, "name") as string;
            var schema = Read(m, "inputSchema") as Map;
            var props = Read(schema, "properties") as Map;
            if (props == null && schema != null) { props = new Map(); schema["properties"] = props; }
            if (name == "model_info") {
                m["description"] = (string)m["description"] + " " + ReceiptIdHelp;
                props["receipt_id"] = new Map { {"type","string"}, {"pattern","^[0-9a-f]{32}$"} };
            } else if (props != null && props.ContainsKey("model_token")) {
                if (name == "save_project") {
                    var item = new Map {
                        {"type","object"}, {"additionalProperties",false},
                        {"required", new object[]{"target","axis","value_mm","tolerance_mm","source"}},
                        {"properties", new Map {
                            {"target", new Map {{"type","string"},{"minLength",1},{"maxLength",128}}},
                            {"axis", new Map {{"type","string"},{"enum", new object[]{"x","y","z"}}}},
                            {"value_mm", new Map {{"type","number"},{"minimum",0.001},{"maximum",1000000}}},
                            {"tolerance_mm", new Map {{"type","number"},{"minimum",0},{"maximum",1000}}},
                            {"source", new Map {{"type","string"},{"minLength",1},{"maxLength",300}}}
                        }}
                    };
                    props["locked_sizes"] = new Map {{"type","array"},{"maxItems",MaxLockedSizes},{"items",item}};
                }
                props["request_id"] = new Map { {"type","string"}, {"pattern","^[0-9a-f]{32}$"}, {"description", RequestIdHelp} };
            }
            tools.Add(m);
        }
        return tools.ToArray();
    }
    static object[] BaseCatalog() {
        var xyz = new { type = "array", items = new {type = "number", minimum = -1000000, maximum = 1000000}, minItems = 3, maxItems = 3 };
        var dims = new { type = "array", items = new {type = "number", minimum = 1, maximum = 1000000}, minItems = 3, maxItems = 3 };
        var scaleSchema = new { type = "array", items = new {type = "number", minimum = 0.01, maximum = 100}, minItems = 3, maxItems = 3 };
        var rotSchema = new { type = "number", minimum = -360, maximum = 360 };
        var rot3Schema = new { type = "array", minItems = 3, maxItems = 3, items = rotSchema };
        var mirrorSchema = new { type = "string", @enum = new[]{"X","Y","Z"} };
        var rgbSchema = new { type = "array", minItems = 3, maxItems = 3, items = new { type = "integer", minimum = 0, maximum = 255 } };
        var matSchema = new {
            type = "object", additionalProperties = false,
            properties = new {
                name = new { type = "string", minLength = 1, maxLength = 64 },
                rgb = rgbSchema,
                texture = new { type = "string", minLength = 1, maxLength = 128 },
                size_mm = new { type = "array", minItems = 2, maxItems = 2, items = new { type = "number", minimum = 1, maximum = 1000000 } },
                alpha = new { type = "number", minimum = 0.0, maximum = 1.0 },
                pattern = new { type = "object", additionalProperties = false, description = "A picture of real pieces drawn for this size, starting at the lower left corner of the part: tile, brick, stone, wood boards or roof tiles. size_mm is the piece, along its row and across it (usual: tile 600x600, brick 220x60, stone 600x300, wood 1200x120, roof 300x340); for a roof the style gives the covering: flat or wave concrete tiles, glazed, interlocking clay tiles (22 to the square metre), barrel (half-round covers and pans), fish_scale, pointed, slate, shingle (bitumen), sheet (ribbed metal), seam (standing seam), each with its usual visible size; mix_rgb adds up to 5 more colours spread over the pieces; bond grid, half or third shifts the rows; turn runs them the other way. rgb of the material is the colour of the pieces, joint_rgb that of the joints. Ask the user for the size of the pieces or say which usual one you took. For a photo of a real product use texture with size_mm.", required = new[]{"kind"},
                    properties = new { kind = new { type = "string", @enum = new[]{"tile","brick","stone","wood","roof"} },
                        style = new { type = "string", @enum = new[]{"flat","wave","glazed","interlocking","barrel","fish_scale","pointed","slate","shingle","sheet","seam"} },
                        mix_rgb = new { type = "array", minItems = 1, maxItems = 5, items = rgbSchema },
                        size_mm = new { type = "array", minItems = 2, maxItems = 2, items = new { type = "number", minimum = 10, maximum = 5000 } },
                        joint_mm = new { type = "number", minimum = 0, maximum = 50 }, joint_rgb = rgbSchema,
                        bond = new { type = "string", @enum = new[]{"grid","half","third"} }, turn = new { type = "boolean" } } }
            }
        };
        var layerNames = new { type = "array", maxItems = 64, items = new { type = "string", minLength = 1, maxLength = 255 } };
        var tagSchema = new { type = "string", minLength = 1, maxLength = 64 };
        var doorType = new { type = "string", pattern = "^[a-z][a-z0-9_]{1,40}$" };
        var openingShape = new {type="string", @enum=new[]{"arched","half_round","low_arch","rectangular","round"}};
        var parentPathSchema = new { type = "array", minItems = 1, maxItems = 6, items = tagSchema };
        var idList12 = new { type = "array", minItems = 1, maxItems = 12, items = new { type = "string", minLength = 1, maxLength = 64 } };
        var idList128 = new { type = "array", minItems = 1, maxItems = 128, items = new { type = "string", minLength = 1, maxLength = 64 } };
        var curveTolSchema = new { type = "number", minimum = 0.05, maximum = 20, description = "Largest gap between facet and true arc. Default 0.5." };
        var pts2dSchema = new { type = "array", minItems = 2, maxItems = 96, description = "Points [x, y] or [x, y, bulge] in mm.", items = new { type = "array", minItems = 2, maxItems = 3, items = new { type = "number", minimum = -1000000, maximum = 1000000 } } };
        var box = new { type = "object", additionalProperties = false, required = new[]{"name","origin_mm","size_mm"},
            properties = new { name = new {type="string", minLength=1, maxLength=64}, origin_mm = xyz, size_mm = dims,
                rotation_z_deg = rotSchema, rotate_deg = rot3Schema, rgb = rgbSchema, material = matSchema, tag = tagSchema } };
        var meshSchema = new {
            type = "object", additionalProperties = false, required = new[]{"name","vertices_mm","faces"},
            properties = new {
                name = tagSchema,
                vertices_mm = new { type = "array", minItems = 3, maxItems = 512, items = xyz },
                faces = new { type = "array", minItems = 1, maxItems = 512, items = new { type = "array", minItems = 3, maxItems = 64, items = new { type = "integer", minimum = 0, maximum = 511 } } },
                smooth_angle_deg = new { type = "number", minimum = 0, maximum = 180 },
                smooth_edges = new { type = "array", maxItems = 1024, items = new { type = "array", minItems = 2, maxItems = 2, items = new { type = "integer", minimum = 0 } } },
                require_solid = new { type = "boolean" },
                rgb = rgbSchema, material = matSchema, tag = tagSchema
            }
        };
        var curveSchema = new {
            type = "object", additionalProperties = false, required = new[]{"name","points_3d_mm"},
            properties = new {
                name = tagSchema,
                points_3d_mm = new { type = "array", minItems = 2, maxItems = 256, items = xyz },
                closed = new { type = "boolean" },
                weld = new { type = "boolean" },
                tag = tagSchema
            }
        };
        var sweepSchema = new {
            type = "object", additionalProperties = false, required = new[]{"name","profile_2d_mm"},
            properties = new {
                name = tagSchema,
                path_3d_mm = new { type = "array", minItems = 2, maxItems = 128, items = xyz },
                path_2d_mm = new { type = "array", minItems = 2, maxItems = 128, items = pts2dSchema.items },
                plane = new { type = "string", @enum = new[]{"XY","XZ","YZ"} }, origin_mm = xyz,
                rotation_z_deg = rotSchema, curve_tolerance_mm = curveTolSchema,
                closed = new { type = "boolean" },
                profile_2d_mm = pts2dSchema,
                rgb = rgbSchema, material = matSchema, tag = tagSchema
            }
        };
        var boolOpSchema = new {
            type = "object", additionalProperties = false, required = new[]{"operation"},
            properties = new {
                operation = new { type = "string", @enum = new[]{"subtract","trim","union","intersect"} },
                target_id = tagSchema, target_name = tagSchema,
                tool_id = tagSchema, tool_name = tagSchema,
                result_name = tagSchema
            }
        };
        var assignSchema = new {
            type = "object", additionalProperties = false, required = new[]{"material"},
            properties = new { target_id = tagSchema, target_name = tagSchema, material = matSchema, tag = tagSchema }
        };
        var transformOpSchema = new {
            type = "object", additionalProperties = false,
            properties = new {
                target_id = tagSchema, target_name = tagSchema,
                translate_mm = xyz, rotate_z_deg = rotSchema, rotate_deg = rot3Schema,
                mirror = mirrorSchema, scale = scaleSchema, pivot_mm = xyz
            }
        };
        var linearArraySchema = new {
            type = "object", additionalProperties = false, required = new[]{"count","step_mm"},
            properties = new {
                count = new { type = "integer", minimum = 2, maximum = 64 },
                step_mm = xyz,
                step_rotate_z_deg = rotSchema
            }
        };
        var cloneSchema = new {
            type = "object", additionalProperties = false,
            properties = new {
                source_id = tagSchema, source_name = tagSchema, name = tagSchema,
                translate_mm = xyz, place_min_mm = xyz,
                rotate_z_deg = rotSchema, rotate_deg = rot3Schema,
                mirror = mirrorSchema, scale = scaleSchema,
                linear_array = linearArraySchema,
                rgb = rgbSchema, material = matSchema, tag = tagSchema
            }
        };
        var placementSchema = new {
            type = "object", additionalProperties = false, required = new[]{"file","origin_mm"},
            properties = new {
                file = new { type = "string", minLength = 1, maxLength = 128 },
                name = tagSchema, origin_mm = xyz,
                rotate_z_deg = rotSchema, rotate_deg = rot3Schema,
                mirror = mirrorSchema, scale = scaleSchema, tag = tagSchema
            }
        };
        return new object[] {
            new { name = "model_info", description = "Read active SketchUp model title, version, entity count, materials_dir, captures_dir, components_dir and model_token.",
                  inputSchema = new {type="object", properties=new Map(), additionalProperties=false},
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "list_materials", description = "List materials in the active SketchUp model and texture image files in ~/.ai_sketch_bridge/materials/.",
                  inputSchema = new {type="object", properties=new Map(), additionalProperties=false},
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "list_entities", description = "List top-level Groups and ComponentInstances (or only_selected) with persistent_id, name, definition, material, tag, world bounds_mm, and grouped summary.",
                  inputSchema = new {type="object", additionalProperties=false,
                      properties = new {
                          limit = new { type = "integer", minimum = 1, maximum = 200 },
                          name_contains = new { type = "string", maxLength = 64 },
                          only_selected = new { type = "boolean" }
                      } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "inspect_entities", description = "Deep-inspect selected Groups/ComponentInstances (or up to 12 target_ids): world bounds_mm, origin_mm, rotation_z_deg, nested materials with texture sizes, direct children, horizontal Z levels, and major vertical/chamfered faces.",
                  inputSchema = new {type="object", additionalProperties=false,
                      properties = new { target_ids = idList12 } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "capture_view", description = "Save the SketchUp view as an image in ~/.ai_sketch_bridge/captures/. Without views: the current view (zoom_to_ids frames parts first). With views: up to 8 pictures in one call, each with a preset (front, back, left, right, top, front_left, front_right, back_left, back_right; front looks from -Y) or eye_mm and target_mm, and optional hide_tags (for example hide walls to see a stair) and zoom_to_ids. The user's camera and tags are put back. After building, capture front_left, back_right and the straight views and look at them before saying it is done.",
                  inputSchema = new {type="object", additionalProperties=false,
                      properties = new {
                          filename = new { type = "string", minLength = 1, maxLength = 128 },
                          width = new { type = "integer", minimum = 320, maximum = 1920 },
                          height = new { type = "integer", minimum = 240, maximum = 1080 },
                          zoom_to_ids = new { type = "array", minItems = 1, maxItems = 64, items = tagSchema },
                          views = new { type = "array", minItems = 1, maxItems = 8, items = new { type = "object", additionalProperties = false,
                              properties = new {
                                  name = new { type = "string", pattern = "^[A-Za-z0-9_-]{1,32}$" },
                                  preset = new { type = "string", @enum = new[]{"front","back","left","right","top","front_left","front_right","back_left","back_right"} },
                                  eye_mm = xyz, target_mm = xyz, perspective = new { type = "boolean" },
                                  fov_deg = new { type = "number", minimum = 10, maximum = 100 },
                                  hide_tags = new { type = "array", maxItems = 64, items = tagSchema },
                                  zoom_to_ids = new { type = "array", minItems = 1, maxItems = 64, items = tagSchema } } } }
                      } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "list_extensions", description = "List installed SketchUp extensions (name, version, creator, loaded status) via official Sketchup.extensions API.",
                  inputSchema = new {type="object", properties=new Map(), additionalProperties=false},
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "select_entities", description = "Select Groups/ComponentInstances in SketchUp by target_ids or target_names (optionally clearing current selection first).",
                  inputSchema = new {type="object", additionalProperties=false,
                      properties = new {
                          clear = new { type = "boolean" },
                          target_ids = idList128,
                          target_names = idList128
                      } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "read_drawing", description = "Read a DXF (ASCII) or DWG drawing on this computer (read-only; a DWG keeps its texts and dimensions only when AutoCAD is installed there, which the plugin then uses by itself; otherwise prefer a DXF). mode \"recognize\" is the first step for a floor plan: it finds walls, doors, windows, columns and room names by itself and returns them as a draft in mm, with a list of everything to check with the user (layer_roles names the layers when they are unclear, a file with the plans of several floors is answered with that list first: each plan with its title, the storeys it seems to be, its region and the origin_mm that lays it over the others; region picks one plan of a sheet, storey numbers the floor, origin_mm is the point of this plan that lies above the origin of storey 1, so that the storeys line up). mode \"summary\" lists units, extents, layers with entity counts, blocks with sizes and title/attribute texts with positions. mode \"extract\" returns lines, polylines, circles, arcs, texts, dimensions (measured value_mm), block inserts (bbox_mm, attributes) and hatches inside a region, filtered by layers and types, in mm relative to origin_mm; expand_blocks returns the geometry inside named blocks such as grid blocks. Build a dimension table from it and have the user approve it before modeling. It does not decide what a layer means: ask the user when layer names are unclear.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"path"},
                      properties = new {
                          path = new { type = "string", minLength = 1, maxLength = 1024 },
                          mode = new { type = "string", @enum = new[]{"summary","extract","recognize"} },
                          region = new { type = "object", additionalProperties = false, required = new[]{"min_mm","max_mm"},
                              properties = new {
                                  min_mm = new { type = "array", minItems = 2, maxItems = 2, items = new { type = "number" } },
                                  max_mm = new { type = "array", minItems = 2, maxItems = 2, items = new { type = "number" } }
                              } },
                          origin_mm = new { type = "array", minItems = 2, maxItems = 2, items = new { type = "number" } },
                          layers = new { type = "array", minItems = 1, maxItems = 64, items = new { type = "string", minLength = 1, maxLength = 255 } },
                          types = new { type = "array", minItems = 1, maxItems = 8, items = new { type = "string", @enum = new[]{"line","polyline","circle","arc","text","dimension","insert","hatch"} } },
                          expand_blocks = new { type = "array", minItems = 1, maxItems = 16, items = new { type = "string", minLength = 1, maxLength = 255 } },
                          limit = new { type = "integer", minimum = 1, maximum = 2000 },
                          layer_roles = new { type = "object", additionalProperties = false, properties = new {
                              wall = layerNames, door = layerNames, window = layerNames, column = layerNames, ignore = layerNames } },
                          storey = new { type = "integer", minimum = 1, maximum = 60 }
                      } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "check_clashes", description = "Find solids that run into each other (a stair tread through a wall, a window on a solid wall, overlapping walls). Read-only. Measures each overlap with SketchUp Pro solid intersection on temporary copies and returns volume_mm3, overlap box and both parts with id, path and tag. Touching faces thinner than tolerance_mm are ignored. target_ids limits the check to the parts inside those placed instances (other copies of the same component elsewhere are not targets) against the whole model. The temporary copies live in an operation that is always undone: the file is not marked modified and nothing enters Undo, but other extensions watching the model may see a scratch group added and removed.",
                  inputSchema = new {type="object", additionalProperties=false,
                      properties = new { target_ids = new {type="array", minItems=1, maxItems=64, items=tagSchema},
                          tolerance_mm = new {type="number", minimum=0.1, maximum=100}, limit = new {type="integer", minimum=1, maximum=200} } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "check_model", description = "Check the model before making sections or handing it over. Read-only. Lists parts that are not solid, closed parts whose faces point inwards, parts with no tag on them or any group above, faces loose beside nested groups, and edges that only split a flat face, each with id, path and tag. It also checks doors and windows (A-DOOR/A-WINDOW tags, Frame/Mullion/Transom/Glass names): bars or glass outside the depth of their frame, bars running past their frame and bars with no frame; then rebuild that opening with plan_arch_opening or plan_opening. It lists mouldings grouped inside a wall, door or window (keep each one a group of its own) and top-level groups with no name. It also checks joints on the real faces (5 mm tolerance, each row with the measured distance_mm): railing balusters whose top misses the handrail or whose foot misses the tread or slab, neighbouring parts 5-50 mm apart, parts hanging with nothing under or beside them within 300 mm, soil or water not touching its container on every side, and railings with no floor under them. plan_check compares every wall, column and opening built with create_walls with the plan it was built from: what moved, changed size, is missing or was added. standard tells how the model is organised, apart from faults: parts with no m_* material tag, no name, outside a storey group, and colours on walls, beams, columns or slabs that belong on a finish.",
                  inputSchema = new {type="object", additionalProperties=false, properties = new { limit = new {type="integer", minimum=1, maximum=200} } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "create_boxes", description = "Create 1–64 named box groups in world mm with optional 3D rotation (rotate_deg/rotation_z_deg), nested parent_path, materials/textures and tags. Only for plain rectangular blocks: for folded, angled, L/U-shaped, chamfered or curved parts use create_extrusions or extrude_svg.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","boxes"},
                      properties = new { model_token = new {type="string"}, parent_group = tagSchema, parent_path = parentPathSchema,
                          boxes = new {type="array", minItems=1, maxItems=64, items=box} } },
                  annotations = new {readOnlyHint=false, destructiveHint=false, openWorldHint=false, idempotentHint=false} },
            new { name = "create_extrusions", description = "Extrude 1–12 closed 2D profiles as solid groups with real holes (holes_mm) and true arcs: a point [x, y, bulge] bends the segment that starts there, bulge = 2*rise/chord, positive = left turn. Curved facets are smoothed automatically. Optional 3D rotation (rotate_deg/rotation_z_deg), nested parent_path, materials/textures and tags.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","profiles"},
                      properties = new { model_token = new {type="string"}, parent_group = tagSchema, parent_path = parentPathSchema,
                          profiles = new {type="array", minItems=1, maxItems=12, items=new {
                              type="object", additionalProperties=false, required=new[]{"name","origin_mm","plane","points_mm","depth_mm"},
                              properties=new { name=tagSchema, origin_mm=xyz,
                                  plane=new {type="string",@enum=new[]{"XY","XZ","YZ"}}, depth_mm=new {type="number",minimum=1,maximum=1000000},
                                  points_mm=pts2dSchema, holes_mm=new {type="array",maxItems=24,items=pts2dSchema}, curve_tolerance_mm=curveTolSchema,
                                  rotation_z_deg=rotSchema, rotate_deg=rot3Schema, rgb=rgbSchema, material=matSchema, tag=tagSchema }
                          }} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_walls", description = "Build all walls, columns, beams and slabs of a house in one call, openings cut in, storeys stacked, straight from the parts that read_drawing mode recognize returns or that plan_project keeps (up to 400 parts, one question to the user, one Undo). Pass the parts as they are: walls and columns with x_from, x_to, y_from, y_to in mm; doors, windows and openings with in = the id of their wall. storeys gives for each storey base_mm (where its walls start, the finished floor) and top_mm (underside of the slab or beam above). An opening takes its own base_mm and height_mm, counted from the floor of its storey, else defaults; arch_rise_mm gives it an arched head (half its width = half round, height_mm is to the crown) and round: true makes a circle. A wall may have its own base_mm, height_mm, or top_points_mm [[distance from its left or front end, height], ...] for a stepped or sloped top. Beams and slabs go in the same list and hang from the floor they carry: a slab of storey 2 has its top at base_mm of storey 2 (top_mm shifts it, e.g. -50 under a screed), height_mm is its thickness, points_mm and holes_mm give an outline that is not a rectangle and stair holes; a beam has its box in plan and height_mm = its depth from the top of the slab, as written 200x400 on drawings. A roof slab needs a storey of its own. With a beam or slab in the list the parts are made to meet (fit): columns run through, beams stop at columns and deeper beams, every slab is divided into the fields between the beams and lies level with them, walls are cut at columns and end under the beam or slab above, unless they have height_mm or top_points_mm. slab_joint over_beams keeps a slab whole on top of its beams. The foundation has types of its own: footing and ground_beam (top_mm and height_mm), plinth (bricks on a ground beam: base_mm and height_mm); put them in a storey of their own, such as name MONG with the base_mm of the ground floor, levels counted from there, negative below. blinding lays lean concrete under all of them: thick_mm, edge_mm past the edges, plot_mm [x_from, y_from, x_to, y_to] where it must stop. lintels lays a concrete lintel over every straight opening, as a part of its own set into the wall: height_mm, bearing_mm on each side; edit_openings moves it with the opening. Sizes of the foundation and of lintels come from the structural drawing or the user, never from you. fit: true does the same for walls and columns alone. Give all parts of a house in one call, or parts drawn before are not taken into account. Heights are not in a floor plan: get them from the user or a section before calling. Everything is checked first; if a part does not fit, nothing is drawn and every problem is listed. Returns the measured box of each part (built) for plan_project, and keeps the plan in the model so check_model and read_project can compare the walls with it later. Other types are listed in not_built. Storeys, kinds and materials are grouped and tagged by themselves (LVL-xx, A-WALL, A-PLINTH or S-*, m_brick or m_concrete); leave the frame without colours, they come with create_finishes.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","parts","storeys"},
                      properties = new { model_token = new {type="string"}, parent_path = parentPathSchema,
                          parts = new {type="array", minItems=1, maxItems=400, items=new {type="object", additionalProperties=false, required=new[]{"id","type"},
                              properties = new { id = tagSchema, type = new {type="string", minLength=1, maxLength=32}, storey = new {type="integer", minimum=1, maximum=60},
                                  x_from = new {type="number"}, x_to = new {type="number"}, y_from = new {type="number"}, y_to = new {type="number"},
                                  @in = tagSchema, base_mm = new {type="number"}, height_mm = new {type="number"},
                                  top_points_mm = new {type="array", minItems=2, maxItems=40, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                                  arch_rise_mm = new {type="number", minimum=0}, round = new {type="boolean"}, top_mm = new {type="number"},
                                  points_mm = new {type="array", minItems=3, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                                  holes_mm = new {type="array", maxItems=20, items=new {type="array", minItems=3, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}}},
                                  @from = new {type="string", maxLength=64}, note = new {type="string", maxLength=400} } } },
                          storeys = new {type="array", minItems=1, maxItems=60, items=new {type="object", additionalProperties=false, required=new[]{"storey","base_mm","top_mm"},
                              properties = new { storey = new {type="integer", minimum=1, maximum=60}, name = tagSchema, base_mm = new {type="number"}, top_mm = new {type="number"} } } },
                          defaults = new {type="object", additionalProperties=false,
                              properties = new { door_height_mm = new {type="number"}, window_base_mm = new {type="number"}, window_height_mm = new {type="number"} } },
                          origin_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}},
                          wall_tag = tagSchema, column_tag = tagSchema, beam_tag = tagSchema, slab_tag = tagSchema,
                          wall_material = matSchema, column_material = matSchema, beam_material = matSchema, slab_material = matSchema, fit = new {type="boolean"},
                          slab_joint = new {type="string", @enum=new[]{"between_beams","over_beams"}},
                          blinding = new {type="object", additionalProperties=false, required=new[]{"thick_mm","edge_mm"}, properties = new { thick_mm = new {type="number", minimum=20, maximum=500}, edge_mm = new {type="number", minimum=0, maximum=1000}, plot_mm = new {type="array", minItems=4, maxItems=4, items=new {type="number"}} } },
                          lintels = new {type="object", additionalProperties=false, required=new[]{"height_mm","bearing_mm"}, properties = new { height_mm = new {type="number", minimum=50, maximum=1000}, bearing_mm = new {type="number", minimum=0, maximum=1000} } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_finishes", description = "Draw floor finishes, wall tiles, ceilings and cladding in one call (one question to the user, one Undo) on walls, columns, beams and slabs built with create_walls or the 2D plan. Sizes and points are the same mm as the parts of that plan. rooms: give at_mm, a point inside the room, and the plugin finds the outline between the walls by itself; for an open room give points_mm, its outline. Per room: floor (thick_mm, kind), which lies on the slab, leaves stair holes open and runs through the doors unless threshold is false; walls (thick_mm, kind, height_mm above the floor, else up to the beam, slab or ceiling), one panel per stretch of wall with doors and windows cut out; ceiling (thick_mm, kind, height_mm above the floor). faces: cladding on one side of one wall or column, such as stone outside: wall, side (front has the smaller y, back the larger, left the smaller x, right the larger), from_mm and to_mm along it, base_mm above the start of the storey, height_mm; from_mm may be negative and to_mm longer than the wall, to go round a corner. whole true makes one sheet over everything of that storey that lies in one plane with the wall and is joined to it: walls, columns, beams and slab edges, with the openings cut out; give all sides of the house in one call and the corners are closed. Make such a sheet 15 mm thick, paint too: through a thinner one the edges behind it show as dots from afar. base_mm below 0 takes it down over the edge of the floor slab. kind gives the tag a section is hatched by: tile, stone, wood, gypsum, paint, board, metal. material is what the picture shows; give a texture its real tile size in size_mm, and it starts in the corner of each room. Colours belong here, not on the walls and slabs behind. Do this after the walls and before the doors, which stand on the finished floor. Do not guess thicknesses, heights or which rooms are tiled: read them from the drawing or ask. No wall plaster unless the user wants it. Everything is checked first; if something does not fit, nothing is drawn and every problem is listed. Returns the measured square metres per room.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"}, house = tagSchema,
                          rooms = new {type="array", minItems=1, maxItems=60, items=new {type="object", additionalProperties=false, required=new[]{"id"},
                              properties = new { id = tagSchema, storey = tagSchema, at_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}},
                                  points_mm = new {type="array", minItems=4, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                                  floor = new {type="object", additionalProperties=false, required=new[]{"thick_mm","kind"}, properties = new { thick_mm = new {type="number", minimum=1, maximum=300}, kind = new {type="string", @enum=new[]{"tile","stone","wood","gypsum","paint","board","metal"}}, material = matSchema, threshold = new {type="boolean"} } },
                                  walls = new {type="object", additionalProperties=false, required=new[]{"thick_mm","kind"}, properties = new { thick_mm = new {type="number", minimum=1, maximum=300}, kind = new {type="string", @enum=new[]{"tile","stone","wood","gypsum","paint","board","metal"}}, material = matSchema, height_mm = new {type="number"} } },
                                  ceiling = new {type="object", additionalProperties=false, required=new[]{"thick_mm","kind","height_mm"}, properties = new { thick_mm = new {type="number", minimum=1, maximum=300}, kind = new {type="string", @enum=new[]{"tile","stone","wood","gypsum","paint","board","metal"}}, material = matSchema, height_mm = new {type="number"} } } } } },
                          faces = new {type="array", minItems=1, maxItems=100, items=new {type="object", additionalProperties=false, required=new[]{"id","wall","side","thick_mm","kind"},
                              properties = new { id = tagSchema, storey = tagSchema, wall = tagSchema, side = new {type="string", @enum=new[]{"front","back","left","right"}},
                                  from_mm = new {type="number"}, to_mm = new {type="number"}, base_mm = new {type="number"}, height_mm = new {type="number"}, whole = new {type="boolean"}, thick_mm = new {type="number", minimum=1, maximum=300}, kind = new {type="string", @enum=new[]{"tile","stone","wood","gypsum","paint","board","metal"}}, material = matSchema } } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "hide_seams", description = "Hide the lines between walls, columns, beams, slabs and finishes that lie in one plane and have the same colour, so a perspective shows one surface instead of the frame behind it. The parts stay separate solids for sections and quantities: only their shared edges go on the tag A-SEAM, which is turned off. A line that is a seam for part of its length is cut there first; lines at a corner, a step or a change of colour stay. Call it after the walls, structure and finishes are done, and again after they were changed. show true turns the lines back on. One Undo.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"}, properties = new { model_token = new {type="string"}, show = new {type="boolean"} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "edit_openings", description = "Move, resize, add or remove doors and windows in a wall that is already built, without rebuilding the wall: it keeps its id, name, tag and material. Call inspect_entities on the wall first: its wall.openings lists each opening with an id and sizes in mm, from_mm/to_mm measured along the wall from start_mm, sill_mm/head_mm measured up from the bottom of the wall (sill 0 = door); arch_rise_mm is there for an arched head and round: true for a circle. In changes, give the id with only the sizes that change, or the id with remove: true, or no id to add an opening (from_mm, to_mm, head_mm, and sill_mm for a window). arch_rise_mm makes the head one arc: its height from where the arc starts to its crown at head_mm, at most half the width (= half round); 0 makes it straight again. round: true makes the opening a circle as wide as from_mm to to_mm. A half round stays half round at another width. Works on any straight upright wall part. Door and window parts standing in the opening are not moved.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","wall_id","changes"},
                      properties = new { model_token = new {type="string"}, wall_id = tagSchema,
                          changes = new {type="array", minItems=1, maxItems=24, items=new {type="object", additionalProperties=false,
                              properties = new { id = new {type="string", pattern="^o[0-9]{1,3}$"}, remove = new {type="boolean"},
                                  from_mm = new {type="number"}, to_mm = new {type="number"}, sill_mm = new {type="number"}, head_mm = new {type="number"}, arch_rise_mm = new {type="number", minimum=0}, round = new {type="boolean"} } } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "fit_to_part", description = "Cut or lengthen the end of parts so that they lie exactly on the surface of the part they meet, curved, sloped, creased or stepped: a transom or mullion under an arch, a rail between posts, a beam on a round column, truss and space-frame members on a chord, tube or node, a wall under a stair flight or sloped roof. Use it for every bar_end_open and wall_top_open row of check_model, instead of leaving a square end or guessing an angle. part_id is the part itself (not the group around it); to_ids are the parts it meets, a group counts with everything in it. A bar is fitted along its length: each end that is near the other part, or only the end that direction [x, y, z] points out of. Any other part, such as a wall, is fitted upwards unless direction says otherwise, and keeps its height where nothing is above it. gap_mm leaves a joint open on purpose. Id, name, tag and materials stay; the part it meets is not changed. Up to 64 fits, one question to the user, one Undo.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","fits"},
                      properties = new { model_token = new {type="string"},
                          fits = new {type="array", minItems=1, maxItems=64, items=new {type="object", additionalProperties=false, required=new[]{"part_id","to_ids"},
                              properties = new { part_id = tagSchema, to_ids = new {type="array", minItems=1, maxItems=16, items=tagSchema},
                                  direction = new {type="array", minItems=3, maxItems=3, items=new {type="number"}}, gap_mm = new {type="number", minimum=0, maximum=100} } } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "place_doors", description = "Put doors and windows of the type library into the openings of walls, and change them in place later: another type, size, hinge side or options is a rebuild, never a stretch. plan_doors without openings lists the types with their size limits (needs the planning server, like every type). Choose the openings with wall_ids (every opening of these walls), openings (single ones: wall_id and opening_id as inspect_entities lists them; or, to cut a new opening into solid wall, wall_id with from_mm = its left jamb measured from the start of the wall, width_mm, height_mm and sill_mm), door_ids (units placed before), selection: true (what the user selected in SketchUp) or all: true. Give door_type and window_type for all of them, or type for one kind or one opening. The size comes from the opening itself, so openings of different sizes go in one call; width_mm, height_mm and sill_mm change the opening and its unit together (width about its middle); equal ones share a component and a code (D1, W1). options takes the fields of plan_door_window: profile, materials, casing, leaves, handle, leaf_design... flip: true swaps outside and inside. A unit already in the opening is replaced where it stands; anything else in it is reported and left alone. Arched and round openings are read from the wall and get frame, leaves and glass on the same arc (types with opening arched or round need such an opening). opening_shape first gives the opening another shape in its own width and height: arched (keeps an arch that is there, else half_round), half_round, low_arch, rectangular, or round (a circle about its middle). After moving or resizing an opening call it again with door_ids and no type. tag_map puts parts on the tags of the company template, such as {\"A-DOOR\": \"Doors\"}; the file remembers it. dry_run: true lists the openings, their sizes and what stands in them without building. One question to the user, one Undo.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"},
                          wall_ids = new {type="array", minItems=1, maxItems=200, items=tagSchema}, door_ids = new {type="array", minItems=1, maxItems=200, items=tagSchema},
                          openings = new {type="array", minItems=1, maxItems=200, items=new {type="object", additionalProperties=false, required=new[]{"wall_id"},
                              properties = new { wall_id = tagSchema, opening_id = new {type="string", pattern="^o[0-9]{1,3}$"}, from_mm = new {type="number"},
                                  type = doorType, hinge = new {type="string", @enum=new[]{"left","right","both"}}, swing = new {type="string", @enum=new[]{"in","out"}},
                                  open_deg = new {type="number", minimum=0, maximum=90}, flip = new {type="boolean"}, opening_shape = openingShape,
                                  width_mm = new {type="number", minimum=50}, height_mm = new {type="number", minimum=50}, sill_mm = new {type="number", minimum=0}, options = new {type="object", additionalProperties=true} } } },
                          selection = new {type="boolean"}, all = new {type="boolean"}, door_type = doorType, window_type = doorType,
                          type = doorType, hinge = new {type="string", @enum=new[]{"left","right","both"}}, swing = new {type="string", @enum=new[]{"in","out"}},
                          open_deg = new {type="number", minimum=0, maximum=90}, flip = new {type="boolean"}, opening_shape = openingShape,
                                  width_mm = new {type="number", minimum=50}, height_mm = new {type="number", minimum=50}, sill_mm = new {type="number", minimum=0}, options = new {type="object", additionalProperties=true},
                          tag_map = new {type="object", additionalProperties=new {type="string"}}, dry_run = new {type="boolean"} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_mesh", description = "Create 1–8 true 3D polygon meshes/solids from 3D vertices_mm and face index lists (ideal for sloped hip/L-shaped roofs, gables, chamfers, stairs and angled planes).",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","meshes"},
                      properties = new { model_token = new {type="string"}, parent_group = tagSchema, parent_path = parentPathSchema,
                          meshes = new {type="array", minItems=1, maxItems=8, items=meshSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_curves", description = "Create 1–16 named 3D guide curves/polylines (welded by default) in mm for Curviloft, ClothWorks, Follow Me, or Profile Builder workflows.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","curves"},
                      properties = new { model_token = new {type="string"}, parent_group = tagSchema, parent_path = parentPathSchema,
                          curves = new {type="array", minItems=1, maxItems=16, items=curveSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "follow_me", description = "Sweep 1–8 2D cross-section profiles [right_mm, up_mm]. Use path_2d_mm (plane, origin_mm) for moldings, cornices and arch trims: exact mitres, arcs by bulge. Use path_3d_mm for free 3D paths such as handrails.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","sweeps"},
                      properties = new { model_token = new {type="string"}, parent_group = tagSchema, parent_path = parentPathSchema,
                          sweeps = new {type="array", minItems=1, maxItems=8, items=sweepSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "boolean_solid", description = "Run 1–16 SketchUp Pro Solid Tools boolean operations (subtract, trim, union, intersect) on manifold solids in the same context (e.g. cut window/door openings out of walls or merge L-shaped solids). Preserves target name/material/tag.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","operations"},
                      properties = new { model_token = new {type="string"},
                          operations = new {type="array", minItems=1, maxItems=16, items=boolOpSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=true,openWorldHint=false,idempotentHint=false} },
            new { name = "apply_materials", description = "Apply named materials, texture maps (from ~/.ai_sketch_bridge/materials/ with size_mm, or a pattern of tiles, bricks, stone, boards or roof tiles in real size), and optional tags to up to 64 existing groups.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","assignments"},
                      properties = new { model_token = new {type="string"},
                          assignments = new {type="array", minItems=1, maxItems=64, items=assignSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "group_entities", description = "Wrap existing entities (in model root or parent_path) into a named Group or reusable Component (as_component: true) with optional tag.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","group_name"},
                      properties = new { model_token = new {type="string"}, group_name = tagSchema, tag = tagSchema,
                          as_component = new { type = "boolean" }, parent_group = tagSchema, parent_path = parentPathSchema,
                          target_ids = idList128, target_names = idList128 } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "transform_entities", description = "Move (translate_mm), 3D-rotate (rotate_deg [rx,ry,rz] or rotate_z_deg), mirror (X/Y/Z), and/or scale up to 32 existing Groups/ComponentInstances.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","operations"},
                      properties = new { model_token = new {type="string"},
                          operations = new {type="array", minItems=1, maxItems=32, items=transformOpSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "clone_entities", description = "Clone up to 32 existing Groups/Components (including nested modules) with 3D rotation, mirror, scale, parent_path and optional linear_array (up to 64 copies per item, 500 per call).",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","clones"},
                      properties = new { model_token = new {type="string"}, parent_group = tagSchema, parent_path = parentPathSchema,
                          clones = new {type="array", minItems=1, maxItems=32, items=cloneSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "delete_entities", description = "Delete 1–128 Groups or ComponentInstances matched by target_ids or target_names (undoable). SketchUp asks the user first, except for parts made during the current auto-approved run that nobody has changed since.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"}, target_ids = idList128, target_names = idList128 } },
                  annotations=new {readOnlyHint=false,destructiveHint=true,openWorldHint=false,idempotentHint=false} },
            new { name = "place_component", description = "Load and place 1–16 local .skp library components from ~/.ai_sketch_bridge/components/ with world origin_mm, 3D rotation, mirror, scale, tag and parent_path.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","placements"},
                      properties = new { model_token = new {type="string"}, parent_group = tagSchema, parent_path = parentPathSchema,
                          placements = new {type="array", minItems=1, maxItems=16, items=placementSchema} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_section", description = "Create a named section plane: kind \"plan\" cuts horizontally at elevation_mm + cut_height_mm (default 1200) and looks down; kind \"section\" cuts vertically along line_mm (two plan points) and looks to its left or right. By default it also builds cut faces: one group per material with the material named like the m_* tag of each solid (the office template's hatch material), on a tag SF-<name>. hide_tags are hidden and left out of the cut. One Undo takes the section away. scene: true also makes a scene of the same name; ask for it only when the drawing set (LayOut) needs it, and tell the user to delete such a section with Delete, not Undo: SketchUp 2025 may no longer save a file whose scene lost its section to Undo. fill: \"hatch\" (default) draws CAD hatch patterns per material (ANSI31 brick, concrete with aggregate, cross-hatch block, dots for plaster, zigzag insulation, timber grain, steel, earth, stone, glass) on a light tint of the material colour; \"material\" uses the flat material colour; \"white\" or \"black\" fill every cut. The fill is remembered on the section plane. crop_mm makes a detail (an excerpt): two corners of the area to show, [x, y] in a plan, [distance along line_mm, height] in a section; the view frames it and only parts in it get cut faces. rotate_deg turns a plan view (needs crop_mm): the frame turns counter-clockwise about its middle and the view stands upright on it, the model itself stays; use 90 for a tall plan on a wide sheet. scale is the print scale (75 for 1/75): it draws the cut outline as real black bands cut_line_mm wide on paper (default 0.3, thinner on thin layers, 0 for none), hides joints between parts of one material, and sizes the hatch for that scale. extra_scenes makes that scene plus more on the same cut that hide more tags (layout, dimensions, doors, tiling).",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","name","kind"},
                      properties = new { model_token = new {type="string"}, name = tagSchema, kind = new {type="string", @enum=new[]{"plan","section"}},
                          elevation_mm = new {type="number"}, cut_height_mm = new {type="number", minimum=1, maximum=10000},
                          line_mm = new {type="array", minItems=2, maxItems=2, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                          look = new {type="string", @enum=new[]{"left","right"}}, hide_tags = new {type="array", maxItems=64, items=tagSchema}, faces = new {type="boolean"}, fill = new {type="string", @enum=new[]{"hatch","material","white","black"}},
                          crop_mm = new {type="array", minItems=2, maxItems=2, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                          scale = new {type="number", minimum=1, maximum=2000}, cut_line_mm = new {type="number", minimum=0, maximum=2},
                          rotate_deg = new {type="number", minimum=-360, maximum=360}, scene = new {type="boolean"}, extra_scenes = new {type="array", maxItems=12, items=new {type="object", additionalProperties=false, required=new[]{"name"}, properties=new { name = tagSchema, hide_tags = new {type="array", maxItems=64, items=tagSchema} }}} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_scene_set", description = "Make the scenes of a drawing set in one call from a house built with create_walls or the 2D plan: a plan of every storey, the roof from above, four elevations, the sections given, and two views from outside. Every plan and section comes as a pair on one cut: a flat scene for LayOut and one in perspective (its name ends with - PC), both with hatched cut faces. Names: MB plan, MĐ elevation, MC section, PC perspective. storeys limits the plans to these storey groups; elevations (front, back, left, right) and views (front_right, front_left, back_right, back_left) choose others, an empty list leaves them out; roof false leaves the roof out. sections: name and line_mm, two points in the mm of the plan, look left or right of that line; ask the user where to cut, for example through the stairs and a bathroom. hide_tags_2d are tags to hide in the flat scenes (such as 3D furniture that has a 2D symbol), hide_tags_3d in the perspective ones; ANNO- tags are hidden there anyway. A storey whose cut would lie above the house gets no plan. flat_look technical gives the flat scenes a black and white look (Hidden Line with Color by Tag) with their hatches and texts; colour is the default, and the user switches scenes that exist with the 2D Technical Look button. The flat plans leave out the floor finish, whose pattern would lie under the drawing; the perspective shows it. scale is the print scale (default 100). Sizes on paper are returned for each cut. Do it last, after the finishes, doors and hide_seams. Call it again after the model changed: scenes that exist stay as they are and their cuts are drawn again. The model must have been saved once. Undo right after it breaks the file, as SketchUp 2025 cannot save a scene without its section: tell the user to delete a section together with its scenes, and where copy_with_scenes, the copy kept beside the file, is.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"}, house = tagSchema, storeys = new {type="array", maxItems=20, items=tagSchema},
                          elevations = new {type="array", maxItems=4, items=new {type="string", @enum=new[]{"front","back","left","right"}}},
                          views = new {type="array", maxItems=4, items=new {type="string", @enum=new[]{"front_right","front_left","back_right","back_left"}}},
                          roof = new {type="boolean"}, hide_tags_2d = new {type="array", maxItems=64, items=tagSchema}, hide_tags_3d = new {type="array", maxItems=64, items=tagSchema},
                          sections = new {type="array", maxItems=10, items=new {type="object", additionalProperties=false, required=new[]{"name","line_mm"},
                              properties = new { name = new {type="string", minLength=1, maxLength=40}, line_mm = new {type="array", minItems=2, maxItems=2, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                                  look = new {type="string", @enum=new[]{"left","right"}} } }},
                          cut_height_mm = new {type="number", minimum=1, maximum=10000}, scale = new {type="number", minimum=1, maximum=2000}, cut_line_mm = new {type="number", minimum=0, maximum=2},
                          fill = new {type="string", @enum=new[]{"hatch","material","white","black"}}, flat_look = new {type="string", @enum=new[]{"colour","technical"}} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_build_scenes", description = "Make the scenes that take a house apart the way it is built, from the tags of its groups. TC scenes follow the building site, each with everything before it: blinding, footings, ground beams, tank and pits, plinth, the frame storey by storey, walls with lintels, stairs, roof, floors, other finishes, doors, railings, the rest. BP scenes show one sort of part: foundation, columns and beams, slabs, walls, stairs, roof, finishes, doors. All have one camera. steps false or parts false leaves one of the two out. colors (default true) paints the structure in one colour per sort of part, on the groups, so the sorts tell apart; call again with colors, steps and parts false before making perspectives, it takes only these colours off. Every group of a sort needs the tag of its sort (S-FOOTING, S-TANK, S-PIT, A-STAIR, A-RAILING, A-FINISH-ROOF ...) inside its storey group (LVL-xx); a group without a tag but with such a name gets the tag. never_hidden lists the groups no tag switches: tag them and call again. Call it again after parts were added: the scenes it made before are replaced, others stay. Show the user the steps.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"}, properties = new { model_token = new {type="string"}, steps = new {type="boolean"}, parts = new {type="boolean"}, colors = new {type="boolean"} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "update_section", description = "Rebuild the cut faces of a section plane (by name or section_id) after the model changed: the old cut faces are removed first, so nothing is duplicated. Works on section planes drawn by hand too. fill: \"hatch\" (default) draws CAD hatch patterns per material (ANSI31 brick, concrete with aggregate, cross-hatch block, dots for plaster, zigzag insulation, timber grain, steel, earth, stone, glass) on a light tint of the material colour; \"material\" uses the flat material colour; \"white\" or \"black\" fill every cut. The fill is remembered on the section plane. scale and cut_line_mm work as in create_section and are remembered. crop_mm crops a plane that is already there, also one drawn by hand, and reframes its scene: [x, y] corners in a plan; in a section [position along the cut, height], the position being model X, or model Y for a cut that runs along Y; [] takes the crop away. rotate_deg turns a plan crop as in create_section. paper_size_mm in the answer is the LayOut viewport size that ends exactly at the crop. Scenes keep showing or hiding the cut faces as before; show_in_scenes names the only scenes that show them. hatch_overrides: per-material settings saved in the model and used by every section, keyed like the materials list update_section returns: an m_* tag (m_brick…), or for a part without one its tag and material joined by · (A-WALL · Concrete): pattern (ansi31, ansi32, ansi33, ansi37, concrete, plaster, insulation, wood, earth, stone, glass, membrane, solid), scale_mm, background and line (#rrggbb), fill; an empty object {} resets a material to the automatic hatch. The user can set the same in Extensions > AI Sketch Bridge > Section Hatch.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"}, name = tagSchema, section_id = tagSchema, scale = new {type="number", minimum=1, maximum=2000}, cut_line_mm = new {type="number", minimum=0, maximum=2},
                          crop_mm = new {type="array", maxItems=2, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}}, rotate_deg = new {type="number", minimum=-360, maximum=360},
                          show_in_scenes = new {type="array", minItems=1, maxItems=64, items=tagSchema}, fill = new {type="string", @enum=new[]{"hatch","material","white","black"}},
                          hatch_overrides = new {type="object", maxProperties=64, additionalProperties=new {type="object", additionalProperties=false, properties=new { pattern = new {type="string", @enum=new[]{"ansi31","ansi32","ansi33","ansi37","concrete","plaster","insulation","wood","earth","stone","glass","membrane","solid"}}, scale_mm = new {type="number", minimum=20, maximum=5000}, background = new {type="string", pattern="^#?[0-9a-fA-F]{6}$"}, line = new {type="string", pattern="^#?[0-9a-fA-F]{6}$"}, fill = new {type="string", @enum=new[]{"hatch","material","white","black"}} } } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "create_key_board", description = "Build or rebuild the KEY board: one swatch and label per m_* / face_* / edge_* tag used in the model, with the tag's material, placed beside the model (or at origin_mm) for LayOut. Rebuilding replaces the old board in place.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"}, prefixes = new {type="array", minItems=1, maxItems=8, items=new {type="string", minLength=1, maxLength=16}},
                          swatch_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number", minimum=50, maximum=5000}},
                          text_height_mm = new {type="number", minimum=20, maximum=1000}, origin_mm = new {type="array", minItems=3, maxItems=3, items=new {type="number"}} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "place_entourage", description = "Place trees, plants, people and cars from ~/.ai_sketch_bridge/components/: a .png/.jpg (cut-out with transparency) becomes a face-me image standing on origin_mm, scaled to height_mm; a .skp is scaled uniformly to height_mm. Use it for every tree and plant instead of modelling them from boxes.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","placements"},
                      properties = new { model_token = new {type="string"}, placements = new {type="array", minItems=1, maxItems=24, items=new {type="object", additionalProperties=false, required=new[]{"file","origin_mm","height_mm"},
                          properties = new { file = new {type="string", minLength=1, maxLength=128}, origin_mm = new {type="array", minItems=3, maxItems=3, items=new {type="number"}},
                              height_mm = new {type="number", minimum=100, maximum=40000}, rotate_z_deg = new {type="number"}, name = tagSchema, tag = tagSchema } } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "extrude_svg", description = "Build parts from a 2D vector trace instead of boxes. Send SVG path data (d), one closed path per part (M L H V C S Q T A Z, absolute or relative; inner closed subpaths become holes), traced at mm_per_unit scale (default 1 = mm). view elevation: drawn as seen from the front (x right, y down); each path is pushed back into +Y by depth_mm, starting offset_mm from origin_mm y (negative offset = projects in front of the wall line). view plan: drawn from above (x right, y down = toward the street); each path is pushed up by height_mm from origin_mm z + offset_mm. The drawing's lowest point (or baseline_y) sits on origin_mm. Use it for every part that is not a plain box: folded or angled fins and frames (trace their plan), frames with openings, arches, stepped or sloped parapets, curved canopies. When building from a photo, first show the user the SVG trace and a table of parts (name, plan shape, depth or projection, material) and get approval.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","paths"},
                      properties = new { model_token = new {type="string"}, view = new {type="string", @enum=new[]{"elevation","plan"}},
                          mm_per_unit = new {type="number", minimum=0.01, maximum=1000}, origin_mm = new {type="array", minItems=3, maxItems=3, items=new {type="number"}},
                          rotate_z_deg = new {type="number"}, baseline_y = new {type="number"}, group = tagSchema,
                          paths = new {type="array", minItems=1, maxItems=40, items=new {type="object", additionalProperties=false, required=new[]{"name","d"},
                              properties = new { name = tagSchema, d = new {type="string", minLength=1, maxLength=60000},
                                  depth_mm = new {type="number", minimum=1, maximum=100000}, height_mm = new {type="number", minimum=1, maximum=100000},
                                  offset_mm = new {type="number", minimum=-100000, maximum=100000}, tag = tagSchema, material = tagSchema } } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "find_objects", description = "Find furniture, sanitary fixtures, kitchens, plants, cars and other things among the .skp files of the user's object library, a folder they choose once in SketchUp (Extensions > AI Sketch Bridge > Object Library...). The files are only read. First call it with kind or text (words of the file or folder name, Vietnamese or English, with or without accents): it lists the files that fit, and without either all kinds with their number. Then send up to 12 of them as files: each is measured once and comes back with width_mm (as seen from the front), depth_mm, height_mm, faces, picture (a small picture on this computer, crop_image shows it) and back, the side that goes to the wall in the axes of the file: left is -x, right +x, front -y, back +y. back is a guess until back_confirmed: look at the picture, and pass the right one to place_objects. Choose what fits the room and its doors by real size; above_floor_mm means it is drawn to hang that high; heavy means many faces. Nothing in the model changes.",
                  inputSchema = new {type="object", additionalProperties=false, properties = new { kind = new {type="string", @enum=new[]{"toilet","basin","shower","bath","wardrobe","bed","sofa","desk","dining","tv","fridge","machine","kitchen","cabinet","altar","chair","table","lamp","motorbike","car","plant"}},
                      text = new {type="string", minLength=1, maxLength=80}, files = new {type="array", minItems=1, maxItems=12, items=new {type="string", minLength=1, maxLength=400}}, limit = new {type="integer", minimum=1, maximum=200} } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "place_objects", description = "Place things from the user's object library (find_objects) in the rooms of a house built with create_walls or the 2D plan, in one call with one question and one Undo. For each: id (the name it gets), file, storey (the storey group), at_mm, a point [x, y] in the room in the mm of the plan, where the middle of the piece shall be, and back_to, the wall it stands against: front has the smaller y, back the larger, left the smaller x, right the larger. The plugin turns the piece, moves it along that direction until its back touches the wall or its tiles, and stands it on the finished floor; so give at_mm the right place along the wall. Without back_to it stands around at_mm, turned by turn_deg (0, 90, 180, 270). gap_mm keeps it off the wall, A piece drawn to hang (above_floor_mm in find_objects) keeps that height by itself; base_mm lifts it further, such as a basin on a counter or a lamp. back tells which side of the file goes to the wall when find_objects does not know or guessed wrong; it is remembered. tag replaces the tag of its kind (I-SANITARY, I-FURNITURE, I-CABINET, I-APPLIANCE, I-LIGHTING, I-DECOR). A piece that runs into a wall, column or beam is refused and then nothing is placed; to_look_at names pieces before a window or door, too near to something in front, or overlapping each other: correct these. Do it after create_finishes and the doors. Files that bring lines for the plan show those in plans and the body elsewhere. Which piece goes where is the user's choice unless the drawing shows it: say what you chose. Look at pictures of every room afterwards.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","objects"},
                      properties = new { model_token = new {type="string"}, house = tagSchema, objects = new {type="array", minItems=1, maxItems=40, items=new {type="object", additionalProperties=false, required=new[]{"id","file","at_mm"},
                          properties = new { id = tagSchema, file = new {type="string", minLength=1, maxLength=400}, storey = tagSchema, at_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}},
                              back_to = new {type="string", @enum=new[]{"front","back","left","right"}}, turn_deg = new {type="integer", @enum=new[]{0,90,180,270}}, back = new {type="string", @enum=new[]{"front","back","left","right"}},
                              gap_mm = new {type="number", minimum=0, maximum=5000}, base_mm = new {type="number", minimum=0, maximum=10000}, tag = tagSchema } } } } },
                  annotations = new {readOnlyHint=false, destructiveHint=false, openWorldHint=false, idempotentHint=false} },
            new { name = "annotate_plans", description = "Draw what the flat plans of a house need to be read, in one call with one question and one Undo: grid lines with bubbles, chains of dimensions around the house, room names with their areas, door swings, the way up a stair, floor levels and where the sections lie. The house must be built with create_walls or the 2D plan; all points are the mm of that plan. plans: storey (the storey group), rooms, dims, doors, stairs and levels; leave plans out for grid lines and outer dimensions on every storey. rooms: name as on the drawing, at_mm, the point where the name goes, inside the room; the area between the walls is measured by the plugin; points_mm gives the outline of a room that walls do not close or part from the next; note is a line below, such as the floor level. dims: chains of your own inside the house: axis x measures along x, at_mm is where the line lies on the other axis, points_mm the positions along the axis. Swings of doors made with place_doors are drawn by themselves once hinge and swing were given there; to_look_at names those without: read both from the drawing and set them with place_doors; for doors that were not made that way give doors: hinge_mm and latch_mm, the two ends of the closed leaf, and into_mm, any point on the side it opens to; one row for each leaf. stairs: points_mm, the walking line from the lowest step up, ending where the cut takes the stair away, with text at its foot (default LÊN). levels: at_mm, a free spot; the plugin measures the floor there and writes it from zero_mm, the height in the model that the drawing calls ±0,000 (default 0). Marks of the MC sections in the model come by themselves. Outside there are by itself up to three chains per side: openings below the cut with the corners, grid lines, the whole. sides (front has the smaller y; default front and left) says on which sides chains and bubbles go. grids: id, axis (x: a line at that x) and at, as the drawing names them; without grids those of the 2D plan panel are taken. Do not invent grid lines, room names or door swings: read them from the drawing or ask. Lines and letters have the right size at 1:scale (default 100), so set the LayOut viewport to that scale. The notes lie just under the cut (cut_height_mm, default 1200, the same as in create_scene_set) on a tag for each storey, and only the flat scene MB of that storey shows them. Call it before create_scene_set, or after it: plans that exist get wider paper. After a change in the house call it again with the storeys only: all that was given is remembered and the old notes are replaced. Look at a picture of every plan; move at_mm where a name or level lies on a line or on furniture.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"}, house = tagSchema,
                          plans = new {type="array", minItems=1, maxItems=20, items=new {type="object", additionalProperties=false,
                              properties = new { storey = tagSchema,
                                  rooms = new {type="array", maxItems=40, items=new {type="object", additionalProperties=false, required=new[]{"name","at_mm"},
                                      properties = new { name = new {type="string", minLength=1, maxLength=40}, at_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}}, points_mm = new {type="array", minItems=4, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}}, note = new {type="string", minLength=1, maxLength=40} } } },
                                  dims = new {type="array", maxItems=20, items=new {type="object", additionalProperties=false, required=new[]{"axis","at_mm","points_mm"},
                                      properties = new { axis = new {type="string", @enum=new[]{"x","y"}}, at_mm = new {type="number"}, points_mm = new {type="array", minItems=2, maxItems=40, items=new {type="number"}} } } },
                                  doors = new {type="array", maxItems=80, items=new {type="object", additionalProperties=false, required=new[]{"hinge_mm","latch_mm","into_mm"},
                                      properties = new { hinge_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}}, latch_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}}, into_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}} } } },
                                  stairs = new {type="array", maxItems=10, items=new {type="object", additionalProperties=false, required=new[]{"points_mm"},
                                      properties = new { points_mm = new {type="array", minItems=2, maxItems=40, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}}, text = new {type="string", minLength=1, maxLength=20} } } },
                                  levels = new {type="array", maxItems=40, items=new {type="object", additionalProperties=false, required=new[]{"at_mm"},
                                      properties = new { at_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}} } } } } } },
                          grids = new {type="array", maxItems=60, items=new {type="object", additionalProperties=false, required=new[]{"id","axis","at"},
                              properties = new { id = new {type="string", minLength=1, maxLength=6}, axis = new {type="string", @enum=new[]{"x","y"}}, at = new {type="number"} } } },
                          sides = new {type="array", maxItems=4, items=new {type="string", @enum=new[]{"front","back","left","right"}}},
                          scale = new {type="number", minimum=10, maximum=1000}, cut_height_mm = new {type="number", minimum=100, maximum=10000}, zero_mm = new {type="number", minimum=-1000000, maximum=1000000} } },
                  annotations = new {readOnlyHint=false, destructiveHint=false, openWorldHint=false, idempotentHint=false} },
            new { name = "cover_doors", description = "Turn the doors a company has as .skp drawings into finished samples of the door library. The user puts doors aside for you in SketchUp (Doors and Windows, tab Cửa công ty, button Nhờ AI). Without covers: lists the doors that wait, each with its id, the size, leaves and type the plugin read, and picture (seen from the front) and picture_3d: look at the pictures. With covers: decides about each. how standard rebuilds it with a type of plan_doors (call plan_doors without openings for the list), so every setting stays editable: give type and options (leaves, materials, profile, ...) as in place_doors. how keep saves the drawing itself, cut out and cleaned: for lattices, carvings and whatever no type matches. Set name, kind, width_mm, height_mm or opening_shape where the plugin read them wrong; width and height are the wall opening. Writes only to the sample folder; the original files and the model are not changed. The user places the samples from the library window.",
                  inputSchema = new {type="object", additionalProperties=false, properties = new { covers = new { type="array", minItems=1, maxItems=60, items = new { type="object", additionalProperties=false, required=new[]{"id","how"},
                      properties = new { id = new {type="string", pattern="^s[0-9]{1,6}$"}, how = new {type="string", @enum=new[]{"standard","keep"}}, name = new {type="string", minLength=1, maxLength=60}, kind = new {type="string", @enum=new[]{"door","window"}},
                          width_mm = new {type="number", minimum=100, maximum=12000}, height_mm = new {type="number", minimum=100, maximum=12000}, opening_shape = new {type="string", @enum=new[]{"rectangular","half_round","low_arch","round"}},
                          type = new {type="string", pattern="^[a-z][a-z0-9_]{1,40}$"}, options = new {type="object"} } } } } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "crop_image", description = "Cut a region out of an image file on this computer (png, jpg, jpeg, bmp, tif, webp) at its original resolution, to read small dimension text, levels and labels on a drawing or photo that you only see scaled down. region is [left, top, right, bottom] as shares 0 to 1 of the width and height, from the top left (default: the whole image). The longest side of the result is at most 2000 px; a larger region is scaled down, so crop smaller pieces to read fine text. Read-only: writes a PNG to ~/.ai_sketch_bridge/captures/ and returns its path, the source size and the crop in pixels.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"path"},
                      properties = new { path = new {type="string", minLength=1, maxLength=1024}, region = new {type="array", minItems=4, maxItems=4, items=new {type="number", minimum=0, maximum=1}} } },
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=false} },
            new { name = "read_plan2d", description = "Read the drawing of the 2D plan panel (Extensions > AI Sketch Bridge > 2D Plan) as the user sees it now: plan holds storeys (base_mm, top_mm), grids (grid lines), types (element types with their sizes) and parts (walls, columns, beams, slabs, doors and windows in plan, in mm); null when nothing is drawn yet. changed_in_3d names parts the user changed by hand in the model since they were built. underlays are the drawings the user put under a storey: give read_drawing a .dxf path with its origin_mm and the result lies in the same place as the plan. proposal tells whether the user accepted or declined the last edit_plan2d.A drawing of more than 400 parts comes as parts_per_storey; call again with storey for the parts of one storey. Read-only.",
                  inputSchema = new {type="object", additionalProperties=false, properties=new { storey = new {type="integer", minimum=1, maximum=60} }},
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "edit_plan2d", description = "Change the drawing of the 2D plan panel, which the user draws in as well, so both of you work on one plan and SketchUp follows it. The changes show dashed in the panel until the user takes them; with auto-approve on they are drawn at once. Use this instead of create_walls when read_plan2d returns a plan. add takes new parts with the same fields as create_walls (types wall, column, beam, slab, door, window), change takes an id with only the fields that change, remove takes ids of parts or grid lines; a wall takes its doors with it. storeys and grids add new ones or replace those with the same number or id. underlays puts a drawing file under a storey for the user to see and draw over: path, page of a PDF with its print_scale (100 for 1:100), or for a DXF or DWG the origin_mm, region_mm and scaled_by of that plan from read_drawing recognize. With read, for a DXF or DWG, the plugin reads the walls, columns, doors and windows of that plan by itself and adds them all, so do not copy them into add: give door_height_mm, window_height_mm and window_sill_mm as the user says, layer_roles when a layer name is unclear (as in read_drawing). The answer has their number per storey, left_out and check to go through with the user. A tower floor of a thousand parts takes up to a minute, so send one storey per call. Floors that are all alike: read one, build it, and after the user has checked it copy its storey group upwards with clone_entities. A door or window needs in, its ends along the wall and height_mm, a window base_mm too. Walls that meet should touch, not cross: end one at the face of the other. Beams and slabs of a storey carry its floor. note tells the user in one or two sentences what changes. Do not guess sizes the user has not given.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token"},
                      properties = new { model_token = new {type="string"}, note = new {type="string", maxLength=400},
                          storeys = new {type="array", minItems=1, maxItems=60, items=new {type="object", additionalProperties=false, required=new[]{"storey","base_mm","top_mm"},
                              properties = new { storey = new {type="integer", minimum=1, maximum=60}, name = tagSchema, base_mm = new {type="number"}, top_mm = new {type="number"} } } },
                          grids = new {type="array", minItems=1, maxItems=200, items=new {type="object", additionalProperties=false, required=new[]{"id","axis","at"},
                              properties = new { id = tagSchema, axis = new {type="string", @enum=new[]{"x","y"}}, at = new {type="number"} } } },
                          underlays = new {type="array", minItems=1, maxItems=60, items=new {type="object", additionalProperties=false, required=new[]{"storey","path"},
                              properties = new { storey = new {type="integer", minimum=1, maximum=60}, path = new {type="string", minLength=1, maxLength=1024}, page = new {type="integer", minimum=1, maximum=2000},
                                  print_scale = new {type="number", exclusiveMinimum=0}, scaled_by = new {type="number", exclusiveMinimum=0}, origin_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}},
                                  region_mm = new {type="object", additionalProperties=false, required=new[]{"min_mm","max_mm"}, properties = new { min_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}}, max_mm = new {type="array", minItems=2, maxItems=2, items=new {type="number"}} }},
                                  read = new {type="object", additionalProperties=false, required=new[]{"door_height_mm","window_height_mm","window_sill_mm"}, properties = new {
                                      door_height_mm = new {type="number", exclusiveMinimum=0}, window_height_mm = new {type="number", exclusiveMinimum=0}, window_sill_mm = new {type="number", minimum=0},
                                      layer_roles = new {type="object", additionalProperties=false, properties = new { wall = layerNames, door = layerNames, window = layerNames, column = layerNames, ignore = layerNames }} }} } } },
                          add = new {type="array", minItems=1, maxItems=400, items=new {type="object", additionalProperties=false, required=new[]{"id","type"},
                              properties = new { id = tagSchema, type = new {type="string", @enum=new[]{"wall","column","beam","slab","door","window"}}, storey = new {type="integer", minimum=1, maximum=60},
                                  x_from = new {type="number"}, x_to = new {type="number"}, y_from = new {type="number"}, y_to = new {type="number"},
                                  base_mm = new {type="number"}, height_mm = new {type="number"}, top_mm = new {type="number"}, @in = tagSchema,
                                  points_mm = new {type="array", minItems=3, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                                  holes_mm = new {type="array", maxItems=20, items=new {type="array", minItems=3, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}}} } } },
                          change = new {type="array", minItems=1, maxItems=400, items=new {type="object", additionalProperties=false, required=new[]{"id"},
                              properties = new { id = tagSchema, storey = new {type="integer", minimum=1, maximum=60},
                                  x_from = new {type="number"}, x_to = new {type="number"}, y_from = new {type="number"}, y_to = new {type="number"},
                                  base_mm = new {type="number"}, height_mm = new {type="number"}, top_mm = new {type="number"}, @in = tagSchema,
                                  points_mm = new {type="array", minItems=3, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}},
                                  holes_mm = new {type="array", maxItems=20, items=new {type="array", minItems=3, maxItems=200, items=new {type="array", minItems=2, maxItems=2, items=new {type="number"}}}} } } },
                          remove = new {type="array", minItems=1, maxItems=400, items=tagSchema} } },
                  annotations = new {readOnlyHint=false, destructiveHint=false, openWorldHint=false, idempotentHint=false} },
            new { name = "read_project", description = "Read the project record kept in this .skp by save_project: record (the JSON object as saved, or null when there is none), revision, saved_at, the reference images with exists and hash_matches (false when the file was moved or changed), and locked_sizes with size_checks: each approved size measured again on the model as pass, fail or unverified. plan_check: the walls, columns and openings built with create_walls, compared with the plan they were built from. Read-only. Call it at the start of every new chat about a model, before building, so work goes on from the saved record instead of starting over.",
                  inputSchema = new {type="object", additionalProperties=false, properties=new Map()},
                  annotations = new {readOnlyHint=true, destructiveHint=false, openWorldHint=false, idempotentHint=true} },
            new { name = "save_project", description = "Keep a project record inside the .skp so any later chat, with any AI client, can go on from it: record is a JSON object of your own (dimensions read from drawings, levels, checklist, assumptions, answers, build progress), at most 64 KB, stored as is without being checked. Send base_revision = the revision read_project returned (0 or none for a model without a record); a stale revision is refused so two chats do not overwrite each other. image_paths: up to 8 reference images on this computer the user chose (png, jpg, jpeg, webp, pdf); in a saved model they are copied to a folder next to the .skp named <model>_AI_Sketch_Bridge, never overwriting another file, and each is kept with its name, path and sha256. One undo step; asks the user like other edits. Nothing is sent to the remote planner. locked_sizes: sizes the user approved (up to 64): target (a part name or persistent id), axis x, y or z along the part's own axes, value_mm, tolerance_mm and source (where the size came from: drawing, dimension text, user). Leave locked_sizes out to keep the saved list, send [] to clear it. read_project and check_model measure them again and answer pass, fail or unverified for each.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","record"},
                      properties = new { model_token = new {type="string"}, record = new {type="object"}, base_revision = new {type="integer", minimum=0},
                          image_paths = new {type="array", minItems=1, maxItems=8, items=new {type="string", minLength=1, maxLength=1024}} } },
                  annotations=new {readOnlyHint=false,destructiveHint=false,openWorldHint=false,idempotentHint=false} },
            new { name = "run_ruby", description = "Run a Ruby script in SketchUp for geometry the other tools cannot build well: arrays of fins or slats, panel cladding, patterned screens, textured materials, many similar parts in one go. Off until the user turns on Extensions > AI Sketch Bridge > Allow AI to run Ruby code; the user sees the whole script and approves each run unless their 30-minute auto-approve is on, and it is one Undo step (undone on error). The script sees model and entities (active entities); use .mm for lengths, put new geometry in named, tagged groups, and do not touch files, network or other models. Prefer plan_* planners for doors, windows, stairs, roofs and mouldings. Returns the script's value, printed output and how many entities it added.",
                  inputSchema = new {type="object", additionalProperties=false, required=new[]{"model_token","code"},
                      properties = new { model_token = new {type="string"}, code = new {type="string", minLength=1, maxLength=30000}, purpose = new {type="string", maxLength=200} } },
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
                    RemoteProtocolVersion = null;
                    RemoteToolsCache = null;
                    RemoteToolsCached = false;
                    var initRes = new Map {
                        { "protocolVersion", protocol },
                        { "capabilities", new { tools = new { listChanged = false } } },
                        { "serverInfo", new { name = Name, version = Version } }
                    };
                    RemoteConfig cfg = ResolveRemoteConfig();
                    if (cfg != null) {
                        string instructions = RemoteInitialize(cfg, protocol, 2500);
                        if (!String.IsNullOrWhiteSpace(instructions)) {
                            initRes["instructions"] = instructions;
                        }
                    }
                    string baseInstructions = initRes.ContainsKey("instructions") ? initRes["instructions"] as string : StaticRemoteFallbackInstructions;
                    initRes["instructions"] = baseInstructions + "\n\n" + LocalModelingGuide;
                    Reply(id, initRes);
                } else if(method == "ping") Reply(id, new Map());
                else if(!ready) Error(id,-32600,"Complete initialization first.");
                else if(method == "tools/list") {
                    object[] localTools = Catalog();
                    RemoteConfig cfg = ResolveRemoteConfig();
                    if (cfg == null) {
                        Reply(id, new { tools = localTools });
                    } else {
                        object[] remoteTools = FetchAllowedRemoteTools(cfg);
                        Reply(id, new { tools = localTools.Concat(remoteTools).ToArray() });
                    }
                } else if(method == "tools/call") {
                    string tool = Read(p,"name") as string;
                    var args = p.ContainsKey("arguments") ? Read(p,"arguments") as Map : new Map();
                    if(args == null) { Error(id,-32602,"arguments must be an object"); continue; }
                    if(KnownTools.Contains(tool)) {
                        try {
                            var values = Call(tool,args);
                            var result = new Map {{"content", new[]{ new { type="text", text=Json.Serialize(values) }}},{"isError",false}};
                            if(protocol=="2025-06-18" || protocol=="2025-11-25") result["structuredContent"]=values;
                            Reply(id,result);
                        } catch(Exception ex) { Reply(id, new {isError=true,content=new[]{new {type="text",text=ex.Message}}}); }
                    } else {
                        RemoteConfig cfg = ResolveRemoteConfig();
                        if (cfg != null && IsAllowedRemoteTool(tool, AllowRemotePattern(cfg)) && IsAdvertisedRemoteTool(cfg, tool)) {
                            try {
                                RejectLocalSecrets(args);
                                if (String.IsNullOrEmpty(RemoteProtocolVersion)) RemoteProtocolVersion = protocol;
                                Map remoteRes = RemoteRpc(cfg, "tools/call", new { name = tool, arguments = args }, 15000);
                                var outRes = new Map();
                                object contentObj = Read(remoteRes, "content");
                                outRes["content"] = contentObj ?? new[] { new { type = "text", text = Json.Serialize(remoteRes) } };
                                outRes["isError"] = Object.Equals(Read(remoteRes, "isError"), true);
                                object sc = Read(remoteRes, "structuredContent");
                                if (sc != null && (protocol == "2025-06-18" || protocol == "2025-11-25")) {
                                    outRes["structuredContent"] = sc;
                                }
                                Reply(id, outRes);
                            } catch(Exception ex) {
                                Reply(id, new { isError = true, content = new[] { new { type = "text", text = ex.Message } } });
                            }
                        } else {
                            Error(id,-32602,"Tool not found");
                        }
                    }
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

