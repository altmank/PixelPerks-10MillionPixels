// In-game overlay v3 for the 10 Million Pixels perks sidecar (mpx.lua). Protocol v3.
// Holds no game logic: Lua writes a text catalog into `buf`, the overlay draws it and posts
// clicks into `req` (1 toggle, 2 buy/accept, 3 unlock, 4 rank up, 5 secondary; req[62]=6 panic;
// req[63]=hovered id+1, owned by the overlay). Lua consumes and clears requests (except 63).
// Class is versioned (MpxMenu19) so a new build can be injected beside older ones without a
// game restart; Lua hides MpxMenu / MpxMenu2 / MpxMenu3 via their static `visible`.
// Init runs on a non-Unity thread, so it only subscribes a one-shot main-thread callback.
//
// Catalog lines (UTF-8, '|' separated, short lines accepted, missing fields default):
//   H|v3|title
//   S|bank|left|pps|cleared%|nUnlocked|nTotal|slotsUsed|slotsMax|bankRaw
//   E|label|secsLeft|secsTotal|kind        kind: buff|bond|contract|insurance
//   N|seq|kind|text  (or N|seq|text)       kind: ok|gold|bad
//   G|group|locked|prog|needText|count|order
//   R|id|T/B|on|title|desc|status|locked|lockText|canUnlock|group||prog|rank|rankText|canRank|tags
//   C|title|active|desc
//   T|id|text (';' = newline)
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using UnityEngine;

public class MpxMenu19 : MonoBehaviour
{
    public static int[] req = new int[64];
    public static byte[] buf = new byte[65536];
    public static int bufLen;
    public static int heartbeat;
    public static int visible = 1;
    public static int tipTest;   // test hook: id+1 forces a tooltip hover (0 = off); req[63] is overlay-owned
    // AoE tools. Lua sets toolMask bits (1 shock X, 2 vortex Z, 4 teleport K, 8 surge J) and cooldowns;
    // C# counts uses (toolFired[i]) / held seconds (vortexHeld) for Lua to charge; surgeMask = colour bits hit.
    public static int grantSkill;    // Lua: skill/upgrade points to grant (main thread)
    public static int grantSilver;   // Lua: number of silver balls to add to the bench (main thread)
    public static int toolMask;
    public static int[] toolFired = new int[4];
    public static float vortexHeld; public static int surgeMask;
    public static float shockCd = 8f, teleCd = 45f, surgeCd = 30f, toolRadius = 30f;
    static float shockNext, teleNext, surgeNext, ringUntil; static Vector2 ringAt; static Color ringCol; static bool vortexActive;
    public static int magnetOn;          // Lua: 1 = Ball Magnet perk active
    public static float magnetRadius = 30f, magnetTurn = 6f;
    public static float magnetHeld;      // seconds held, Lua consumes (charges) and zeroes
    public static int magnetBalls;       // balls affected last frame
    static bool magActive, magRepel; static Vector2 magWorld;
    public static int uiCmd;     // test hook, consumed on read: 1..3 tab (Loadout/Perks/Shop), 10 toggle collapsed, 20+n scroll to n*400,
                                 // 30+n filter chip n (0 all,1 on,2 ready,3 locked), 40+n tier sub-tab n on current page (0 = All), 50 dock window top-right, 999 collapse card, 1000+id expand card id

    static bool inited;
    static MpxMenu19 live;

    public static int Init(string arg)
    {
        if (inited) return 2;
        inited = true;
        Application.onBeforeRender += Boot;
        return 1;
    }

    static void Boot()
    {
        Application.onBeforeRender -= Boot;
        if (live != null) return;
        var go = new GameObject("MpxMenu19");
        DontDestroyOnLoad(go);
        live = go.AddComponent<MpxMenu19>();
    }

    // ------------------------------------------------------------------ model
    class Row
    {
        public int id, rank, maxRank = 3; public bool buy, on, locked, canUnlock, canRank, hasProg;
        public float prog;
        public string title, desc, status, lockText, group, rankText, tags;
        public bool slotFull, combo, offer, running, insured; public string excl;
        public string titleDisp, pips, lockDisp, excludeDisp, progPct;
    }
    class Fx
    {
        public string label, kind; public float left, total;
        int cs = -1; string clock, line, kindClock; // re-formatted only when the whole second changes
        void Tick() { int s = Mathf.Max(0, Mathf.CeilToInt(left)); if (s != cs) { cs = s; clock = (s / 60) + ":" + (s % 60).ToString("00"); line = null; kindClock = null; } }
        public string Line(string hex) { Tick(); return line ?? (line = "<color=#" + hex + ">" + label + "</color>  " + clock); }
        public string KindClock() { Tick(); return kindClock ?? (kindClock = kind + "  " + clock); }
    }
    class Grp { public string name, need, titlesT, titlesB; public bool locked; public float prog; public int count, order; }
    class Combo { public string title, desc; public bool active; }
    class Toast { public string text, disp; public Color col; public float t0; }

    readonly List<Row> rows = new List<Row>();
    readonly List<Fx> fx = new List<Fx>();
    readonly List<Combo> combos = new List<Combo>();
    readonly Dictionary<string, Grp> groups = new Dictionary<string, Grp>();
    readonly Dictionary<string, bool> groupOpen = new Dictionary<string, bool>();
    readonly List<Toast> toasts = new List<Toast>();
    string slotsDisp = "", unlockDisp = "", header = "", bank = "-", leftPx = "-", pps = "-", cleared = "-";
    int unlocked, totalPerks, slotsUsed, slotsMax;
    long bankRaw = -1;
    int tipId = -1; string[] tipLines;
    int toastSeq = -1;
    int seenBeat = -1; float lastBeatTime = -100f;
    float lastReqTime = -100f;
    float pulseT = -100f; Color pulseCol; string pulseText;

    static string F(string[] p, int i) { return i < p.Length ? p[i] : ""; }
    // Lua text is shown in richText styles; a zero-width space after '<' stops it opening a tag.
    static string Esc(string s) { return s.IndexOf('<') < 0 ? s : s.Replace("<", "<\u200B"); }
    static int I(string[] p, int i) { int v; return i < p.Length && int.TryParse(p[i], NumberStyles.Integer, CultureInfo.InvariantCulture, out v) ? v : 0; }
    static float Fl(string[] p, int i) { float v; return i < p.Length && float.TryParse(p[i], NumberStyles.Float, CultureInfo.InvariantCulture, out v) ? v : 0f; }

    byte[] snap = new byte[0];
    void Parse(int len)
    {
        string text = Encoding.UTF8.GetString(snap, 0, len);
        rows.Clear(); fx.Clear(); combos.Clear(); groups.Clear();
        tipId = -1; tipLines = null;
        foreach (var line in text.Split('\n'))
        {
            var p = line.Split('|');
            for (int q = 1; q < p.Length; q++) p[q] = Esc(p[q]);
            if (p.Length < 2) continue;
            switch (p[0])
            {
                case "H": header = p.Length >= 3 ? p[2] : p[1]; break;
                case "S":
                {
                    bank = Compact(F(p, 1)); leftPx = Compact(F(p, 2)); pps = Compact(F(p, 3)); cleared = F(p, 4);
                    unlocked = I(p, 5); totalPerks = I(p, 6); slotsUsed = I(p, 7); slotsMax = I(p, 8);
                    slotsDisp = slotsUsed + "/" + slotsMax; unlockDisp = unlocked + "/" + totalPerks;
                    long nb; if (p.Length > 9 && long.TryParse(p[9], NumberStyles.Integer, CultureInfo.InvariantCulture, out nb)) BankChanged(nb);
                    break;
                }
                case "E":
                {
                    string k = F(p, 4); if (k != "bond" && k != "contract" && k != "insurance") k = "buff";
                    fx.Add(new Fx { label = p[1], left = Fl(p, 2), total = Mathf.Max(1f, Fl(p, 3)), kind = k });
                    break;
                }
                case "N":
                {
                    int seq; if (!int.TryParse(p[1], out seq) || seq == toastSeq) break;
                    if (toastSeq != -1)
                    {
                        string kind = p.Length >= 4 ? p[2] : "ok", t = p.Length >= 4 ? p[3] : F(p, 2);
                        AddToast(t, kind == "gold" ? Gold : kind == "bad" ? Bad : Ok);
                        if (kind == "gold") Sound();
                    }
                    toastSeq = seq;
                    break;
                }
                case "G":
                {
                    var g = new Grp { name = p[1], locked = F(p, 2) == "1", prog = Mathf.Clamp01(Fl(p, 3)), need = F(p, 4), count = I(p, 5), order = I(p, 6) };
                    groups[g.name] = g;
                    break;
                }
                case "C": combos.Add(new Combo { title = p[1], active = F(p, 2) == "1", desc = F(p, 3) }); break;
                case "T":
                {
                    int id; if (int.TryParse(p[1], out id)) { tipId = id; tipLines = F(p, 2).Split(';'); }
                    break;
                }
                case "R":
                {
                    int id; if (!int.TryParse(p[1], out id)) break;
                    var r = new Row { id = id, buy = F(p, 2) == "B", on = F(p, 3) == "1", title = F(p, 4), desc = F(p, 5), status = F(p, 6),
                        locked = F(p, 7) == "1", lockText = F(p, 8), canUnlock = F(p, 9) == "1", group = F(p, 10),
                        hasProg = F(p, 12) != "", prog = Mathf.Clamp01(Fl(p, 12)), rank = I(p, 13), rankText = F(p, 14), canRank = F(p, 15) == "1", tags = F(p, 16) };
                    if (r.tags.Length > 0)
                        foreach (var t in r.tags.Split(','))
                        {
                            if (t == "slotfull") r.slotFull = true; else if (t == "combo") r.combo = true;
                            else if (t == "offer") r.offer = true; else if (t == "running") r.running = true;
                            else if (t == "insured") r.insured = true; else if (t.StartsWith("excl:")) r.excl = t.Substring(5);
                            else if (t.StartsWith("max")) int.TryParse(t.Substring(3), out r.maxRank);
                        }
                    r.titleDisp = r.locked ? "<color=#B4BAC6>" + r.title + "</color>" : r.title;
                    if (r.hasProg) r.progPct = Mathf.RoundToInt(r.prog * 100f) + "%";
                    if (r.rank > 0) r.pips = "<color=#" + (r.locked ? "8A909C" : HGold) + ">RANK " + r.rank + "/" + r.maxRank + "</color>" + (r.canRank && !r.locked ? " <color=#73e68c>UP</color>" : "");
                    r.lockDisp = (r.canUnlock ? "<color=#73e68c>" : "<color=#f07060>") + r.lockText + "</color>";
                    if (!string.IsNullOrEmpty(r.excl)) r.excludeDisp = "replaces " + r.excl;
                    rows.Add(r);
                    break;
                }
            }
        }
        // locked-tier title lists, built once per catalog
        foreach (var g in groups.Values) { g.titlesT = Titles(g.name, false); g.titlesB = Titles(g.name, true); }
        // tier sub-tabs per page (Perks = T rows, Shop = B rows), in catalog order, labels built once
        for (int s = 0; s < 2; s++)
        {
            var names = tierNames[s]; names.Clear(); var labels = tierLabels[s]; labels.Clear();
            labels.Add("All");
            foreach (var r in rows) if (r.buy == (s == 1) && names.IndexOf(r.group ?? "") < 0) names.Add(r.group ?? "");
            for (int k = 0; k < names.Count; k++)
            {
                int tot = 0, un = 0;
                foreach (var r in rows) if (r.buy == (s == 1) && (r.group ?? "") == names[k]) { tot++; if (!r.locked) un++; }
                Grp g; groups.TryGetValue(names[k], out g);
                string rn = k < Roman.Length ? Roman[k] : (k + 1).ToString();
                bool lk = g != null && g.locked;
                labels.Add(lk ? "<color=#8A909C>" + rn + " locked</color>" : s == 1 ? rn + " <color=#B4BAC6>" + tot + "</color>" : rn + " <color=#B4BAC6>" + un + "/" + tot + "</color>");
            }
        }
        equipped = 0; foreach (var r in rows) if (r.on && !r.buy) equipped++;
        loadoutLbl = "Loadout " + (slotsMax > 0 ? slotsUsed + "/" + slotsMax : equipped.ToString()) + (fx.Count > 0 ? "  +" + fx.Count : "");
    }
    readonly List<string>[] tierNames = { new List<string>(), new List<string>() };
    readonly List<string>[] tierLabels = { new List<string> { "All" }, new List<string> { "All" } };
    int equipped; string loadoutLbl = "Loadout";
    string Titles(string group, bool shop)
    {
        var sb = new StringBuilder();
        foreach (var r in rows) if (r.group == group && r.buy == shop) { if (sb.Length > 0) sb.Append(", "); sb.Append(r.title); }
        return sb.Length > 0 ? "<color=#A0A6B4>" + sb + "</color>" : null;
    }

    // "9,960,712" -> "9.96M"; small numbers and non-numbers (e.g. "0.39%") pass through.
    static string Compact(string s)
    {
        long v;
        if (string.IsNullOrEmpty(s) || !long.TryParse(s.Replace(",", ""), NumberStyles.Integer, CultureInfo.InvariantCulture, out v)) return s;
        return v >= 100000 ? Short(v) : s;
    }

    void BankChanged(long nb)
    {
        float now = Time.realtimeSinceStartup;
        if (bankRaw >= 0)
        {
            if (nb < bankRaw && now - lastReqTime < 1.5f) { pulseT = now; pulseCol = Bad; pulseText = "-" + Short(bankRaw - nb); }
            else if (nb > bankRaw * 1.05 && nb - bankRaw > 0) { pulseT = now; pulseCol = Ok; pulseText = null; }
        }
        bankRaw = nb;
    }

    static string Short(long v)
    {
        if (v >= 1000000) return (v / 1e6).ToString("0.##", CultureInfo.InvariantCulture) + "M";
        if (v >= 1000) return (v / 1e3).ToString("0.#", CultureInfo.InvariantCulture) + "K";
        return v.ToString(CultureInfo.InvariantCulture);
    }

    void AddToast(string t, Color c)
    {
        toasts.Add(new Toast { text = t, disp = "<color=#" + Hex(c) + ">" + t + "</color>", col = c, t0 = Time.realtimeSinceStartup });
        while (toasts.Count > 3) toasts.RemoveAt(0);
    }

    void Req(int slot, int v) { req[slot] = v; lastReqTime = Time.realtimeSinceStartup; Sound(); }

    // ------------------------------------------------------------------ sound (best effort)
    bool soundDead, soundLooked; AudioSource snd;
    void Sound()
    {
        if (soundDead) return;
        try
        {
            if (!soundLooked) { soundLooked = true; var bj = FindObjectOfType<ButtonJuice>(); snd = bj != null ? bj.source : null; }
            if (snd != null && snd.clip != null && SoundManager.gameNoisesOn) snd.PlayOneShot(snd.clip, 0.6f * SoundManager.gameNoises);
        }
        catch (Exception) { soundDead = true; }
    }

    // ------------------------------------------------------------------ style
    static Texture2D Tex(Color c) { var t = new Texture2D(1, 1); t.SetPixel(0, 0, c); t.Apply(); t.hideFlags = HideFlags.HideAndDontSave; return t; }
    static readonly Color Gold = new Color(1f, 0.80f, 0.30f), Dim = new Color(0.62f, 0.64f, 0.70f), Ok = new Color(0.45f, 0.90f, 0.55f), Bad = new Color(0.95f, 0.45f, 0.40f),
        Blue = new Color(0.45f, 0.65f, 1f), Grey = new Color(0.60f, 0.60f, 0.62f);

    GUIStyle sWin, sTitle, sHead, sName, sDesc, sStatus, sBtn, sBtnOn, sBtnDim, sTab, sTabOn, sCard, sCardOn, sCardLock, sStat, sStatLbl, sToast, sGroup, sSmall, sHud, sTip, sField, sFloat, sStatCard, sFoot, sHint, sPip, sTipWrap;
    Texture2D tBar, tBarBg, tWhite, tHud;

    void Styles()
    {
        if (sWin != null) return;
        var bg = Tex(new Color(0.08f, 0.09f, 0.12f, 0.99f));
        sWin = new GUIStyle(GUI.skin.window) { padding = new RectOffset(12, 12, 38, 10) };
        sWin.normal.background = bg; sWin.onNormal.background = bg;
        sWin.normal.textColor = sWin.onNormal.textColor = Gold; sWin.fontSize = 15; sWin.fontStyle = FontStyle.Bold;

        sTitle = Lbl(15, Gold, FontStyle.Bold); sTitle.alignment = TextAnchor.MiddleLeft; sTitle.wordWrap = false; sTitle.clipping = TextClipping.Clip;
        sHead = Lbl(12, Dim, FontStyle.Normal);
        sName = Lbl(13, Color.white, FontStyle.Bold); sName.alignment = TextAnchor.MiddleLeft; sName.fixedHeight = 24; sName.wordWrap = false;
        sPip = Lbl(10, Gold, FontStyle.Bold); sPip.alignment = TextAnchor.MiddleLeft; sPip.fixedHeight = 24; sPip.wordWrap = false;
        sDesc = Lbl(12, Dim, FontStyle.Normal); sDesc.wordWrap = true;
        sSmall = Lbl(11, Dim, FontStyle.Normal);
        sStatus = Lbl(11, Gold, FontStyle.Normal); sStatus.alignment = TextAnchor.MiddleRight; sStatus.fixedHeight = 24; sStatus.wordWrap = false;
        sStat = Lbl(15, Color.white, FontStyle.Bold); sStat.alignment = TextAnchor.MiddleCenter; sStat.wordWrap = false; sStat.clipping = TextClipping.Clip; sStat.richText = false;
        sStatLbl = Lbl(9, Dim, FontStyle.Normal); sStatLbl.alignment = TextAnchor.MiddleCenter; sStatLbl.wordWrap = false; sStatLbl.clipping = TextClipping.Clip;
        sFoot = Lbl(10, new Color(0.58f, 0.60f, 0.66f), FontStyle.Normal); sFoot.alignment = TextAnchor.MiddleCenter;
        sHint = Lbl(13, new Color(0.42f, 0.44f, 0.50f), FontStyle.Italic); sHint.padding = new RectOffset(8, 6, 4, 4); sHint.alignment = TextAnchor.MiddleLeft;
        sGroup = new GUIStyle(Lbl(11, Gold, FontStyle.Bold)) { margin = new RectOffset(4, 4, 10, 2) };
        sHud = Lbl(11, Color.white, FontStyle.Bold);
        sFloat = Lbl(14, Bad, FontStyle.Bold); sFloat.alignment = TextAnchor.MiddleCenter;

        sBtn = Btn(new Color(0.20f, 0.22f, 0.28f), new Color(0.28f, 0.31f, 0.40f), Color.white);
        sBtnOn = Btn(new Color(0.18f, 0.45f, 0.26f), new Color(0.22f, 0.55f, 0.32f), Color.white);
        sBtnDim = Btn(new Color(0.14f, 0.14f, 0.16f), new Color(0.20f, 0.20f, 0.24f), new Color(0.55f, 0.55f, 0.58f));
        sTab = Btn(new Color(0.13f, 0.14f, 0.18f), new Color(0.20f, 0.22f, 0.28f), Dim);
        sTabOn = Btn(new Color(0.30f, 0.25f, 0.10f), new Color(0.36f, 0.30f, 0.12f), Gold);

        sCard = Box(new Color(0.13f, 0.14f, 0.18f));
        sStatCard = Box(new Color(0.12f, 0.13f, 0.17f));
        sCardOn = Box(new Color(0.12f, 0.20f, 0.15f));
        sCardLock = Box(new Color(0.11f, 0.11f, 0.13f));
        sCardC = CBox(sCard); sCardCOn = CBox(sCardOn); sCardCL = CBox(sCardLock);
        sSmallWrap = new GUIStyle(sSmall) { wordWrap = true };
        sStatus.clipping = TextClipping.Clip;
        sToast = new GUIStyle(GUI.skin.box) { fontSize = 13, fontStyle = FontStyle.Bold, wordWrap = true, alignment = TextAnchor.MiddleCenter, padding = new RectOffset(10, 10, 8, 8), richText = true };
        sToast.normal.background = Tex(new Color(0.10f, 0.11f, 0.14f, 0.95f));
        sTip = new GUIStyle(sToast) { fontSize = 12, fontStyle = FontStyle.Normal, alignment = TextAnchor.UpperLeft, wordWrap = false, richText = false };
        sTip.normal.textColor = Color.white;
        sTipWrap = new GUIStyle(sTip) { wordWrap = true };
        sField = new GUIStyle(GUI.skin.textField) { fontSize = 13, padding = new RectOffset(8, 6, 5, 5), fixedHeight = 26 };
        sField.normal.background = Tex(new Color(0.05f, 0.06f, 0.08f)); sField.focused.background = Tex(new Color(0.07f, 0.08f, 0.11f)); sField.hover.background = sField.normal.background;
        sField.normal.textColor = sField.focused.textColor = sField.hover.textColor = Color.white;
        tBar = Tex(Gold); tBarBg = Tex(new Color(0.2f, 0.2f, 0.25f)); tWhite = Tex(Color.white); tHud = Tex(new Color(0.06f, 0.07f, 0.10f, 0.80f));
    }
    GUIStyle Lbl(int size, Color c, FontStyle f) { var s = new GUIStyle(GUI.skin.label) { fontSize = size, fontStyle = f, richText = true }; s.normal.textColor = c; return s; }
    GUIStyle Btn(Color n, Color h, Color txt)
    {
        var s = new GUIStyle(GUI.skin.button) { fontSize = 12, fontStyle = FontStyle.Bold, padding = new RectOffset(8, 8, 5, 5), richText = true };
        s.normal.background = Tex(n); s.hover.background = Tex(h); s.active.background = Tex(h * 0.8f);
        s.normal.textColor = s.hover.textColor = s.active.textColor = txt;
        return s;
    }
    GUIStyle sCardC, sCardCOn, sCardCL, sSmallWrap;
    static GUIStyle CBox(GUIStyle b) { return new GUIStyle(b) { padding = new RectOffset(8, 8, 3, 3), margin = new RectOffset(2, 2, 2, 2) }; }
    GUIStyle Box(Color c) { var s = new GUIStyle(GUI.skin.box) { padding = new RectOffset(10, 10, 8, 8), margin = new RectOffset(2, 2, 3, 3) }; s.normal.background = Tex(c); return s; }

    void Fill(Rect r, Color c) { var o = GUI.color; GUI.color = c; GUI.DrawTexture(r, tWhite); GUI.color = o; }
    void Bar(Rect r, float f, Color c) { GUI.DrawTexture(r, tBarBg); Fill(new Rect(r.x, r.y, r.width * Mathf.Clamp01(f), r.height), c); }
    void Outline(Rect r, Color c) { Fill(new Rect(r.x, r.y, r.width, 1), c); Fill(new Rect(r.x, r.yMax - 1, r.width, 1), c); Fill(new Rect(r.x, r.y, 1, r.height), c); Fill(new Rect(r.xMax - 1, r.y, 1, r.height), c); }
    static Color KindCol(string k) { return k == "bond" ? Blue : k == "contract" ? Ok : k == "insurance" ? Grey : Gold; }
    static string Hex(Color c) { return c == Gold ? HGold : c == Bad ? HBad : c == Ok ? HOk : c == Blue ? HBlue : c == Grey ? HGrey : ColorUtility.ToHtmlStringRGB(c); }
    const string HGold = "FFCC4D", HBad = "F27366", HOk = "73E68C", HBlue = "73A6FF", HGrey = "99999E";

    // ------------------------------------------------------------------ input shielding
    // While the cursor is over the window (or the search field has focus), stop the game
    // shooting balls / panning the camera. Prior values are remembered and always restored.
    // Restore only if the field still holds what we wrote and the instance is the same one,
    // so a change the game made meanwhile is never overwritten.
    bool shootHeld, savedShoot, lockHeld, savedLock; BallShooting heldBs;
    void Shield(bool over, bool typing)
    {
        try
        {
            var bs = BallShooting.Instance;
            if (over && !shootHeld) { shootHeld = true; heldBs = bs; if (bs != null) { savedShoot = bs.canShootBalls; bs.canShootBalls = false; } }
            else if (!over && shootHeld)
            {
                shootHeld = false;
                if (bs != null && bs == heldBs && !bs.canShootBalls) bs.canShootBalls = savedShoot;
                heldBs = null;
            }
        }
        catch (Exception) { shootHeld = over; heldBs = null; }
        try
        {
            bool want = over || typing;
            if (want && !lockHeld) { lockHeld = true; savedLock = CameraController.inputLocked; CameraController.inputLocked = true; }
            else if (!want && lockHeld) { lockHeld = false; if (CameraController.inputLocked) CameraController.inputLocked = savedLock; }
        }
        catch (Exception) { lockHeld = false; }
    }
    void ReleaseAll() { Shield(false, false); req[63] = 0; hoverId = -1; GUIUtility.keyboardControl = 0; }

    // ------------------------------------------------------------------ layout
    Rect win;
    bool collapsed;
    Vector2 scroll;
    int tab, chip;
    string search = "";
    int[] sub = { 1, 1 };       // tier sub-tab per page (0 = All tiers), Perks / Shop
    int expanded = -1;          // id of the one expanded card (-1 none)
    static readonly string[] Tabs = { "Loadout", "Perks", "Shop" };
    static readonly string[] Chips = { "All", "On", "Ready", "Locked" };
    static readonly string[] ChipLbl = { "Filter: all", "Filter: on", "Filter: ready", "Filter: locked" };
    float scale = 1f, userScale = 1f;
    float panicArm = -100f;
    int hoverId = -1, hoverFrame = -1; Vector2 mouseScaled;
    bool stale; // computed on Layout only, so Layout and Repaint see the same control set
    bool errLogged;

    void Start()
    {
        win = new Rect(PlayerPrefs.GetFloat("mpx.x", 24), PlayerPrefs.GetFloat("mpx.y", 90), 520, 620);
        collapsed = PlayerPrefs.GetInt("mpx.c", 0) == 1;
        chip = Mathf.Clamp(PlayerPrefs.GetInt("mpx.f", 0), 0, 3);
        tab = Mathf.Clamp(PlayerPrefs.GetInt("mpx.t", 0), 0, 2);
        userScale = Mathf.Clamp(PlayerPrefs.GetFloat("mpx.s", 1f), 0.8f, 1.6f);
    }

    void Update()
    {
        try { while (grantSkill > 0 && SkillTreeManager.Instance != null) { grantSkill--; SkillTreeManager.Instance.AquireSkillPoint(); } } catch (Exception ex) { grantSkill = 0; LogOnce(ex); }
        try { while (grantSilver > 0 && BenchManager.Instance != null) { grantSilver--; BenchManager.Instance.AddSilverBallButtonToBench(); } } catch (Exception ex) { grantSilver = 0; LogOnce(ex); }
        try { Magnet(); Tools(); } catch (Exception ex) { LogOnce(ex); }
        int hb = heartbeat;
        if (hb != seenBeat)
        {
            // Copy, then accept only if heartbeat and bufLen did not move during the copy (a torn
            // read is retried next frame). Lua should write buf+bufLen first and bump heartbeat last.
            int len = Mathf.Clamp(bufLen, 0, buf.Length);
            if (snap.Length < len) snap = new byte[buf.Length];
            Buffer.BlockCopy(buf, 0, snap, 0, len);
            if (heartbeat != hb || bufLen != len) return;
            seenBeat = hb; lastBeatTime = Time.realtimeSinceStartup;
            try { Parse(len); } catch (Exception ex) { LogOnce(ex); }
        }
    }

    void LogOnce(Exception ex) { if (errLogged) return; errLogged = true; Debug.LogWarning("[MpxMenu19] " + ex); }

    void Magnet()
    {
        magActive = false;
        if (magnetOn != 1 || !Input.GetKey(KeyCode.V)) { magnetBalls = 0; return; }
        var cam = Camera.main; var bm = BallManager.Instance;
        if (cam == null || bm == null || bm.ballList == null) return;
        magActive = true; magRepel = Input.GetKey(KeyCode.LeftShift) || Input.GetKey(KeyCode.RightShift);
        magWorld = cam.ScreenToWorldPoint(Input.mousePosition);
        float dt = Time.deltaTime; magnetHeld += dt;
        float r2 = magnetRadius * magnetRadius; int n = 0;
        var list = bm.ballList;
        for (int i = 0; i < list.Count; i++)
        {
            var b = list[i]; if (b == null) continue;
            Vector2 p = b.cachedTransform != null ? (Vector2)b.cachedTransform.position : b.simPosition;
            Vector2 d = magWorld - p; float dd = d.sqrMagnitude;
            if (dd > r2 || dd < 0.01f) continue;
            Vector2 want = magRepel ? -d.normalized : d.normalized;
            if (b.isGravityBall) { b.SetGravityDirection(want * 8f); n++; continue; }
            Vector2 v = b.Velocity; float sp = v.magnitude; if (sp < 0.01f) continue;
            Vector2 nv = Vector2.Lerp(v / sp, want, Mathf.Clamp01(magnetTurn * dt)).normalized * sp;
            if (b.UsesGrid) b.simVelocity = nv; else if (b.rb != null) b.rb.linearVelocity = nv;
            n++;
        }
        magnetBalls = n;
    }

    void Tools()
    {
        vortexActive = false;
        if (toolMask == 0) return;
        var cam = Camera.main; var bm = BallManager.Instance;
        if (cam == null || bm == null || bm.ballList == null) return;
        Vector2 at = cam.ScreenToWorldPoint(Input.mousePosition);
        var list = bm.ballList; float r2 = toolRadius * toolRadius; float now = Time.time;
        if ((toolMask & 1) != 0 && Input.GetKeyDown(KeyCode.X) && now >= shockNext)
        {
            for (int i = 0; i < list.Count; i++) { var b = list[i]; if (b == null) continue; Vector2 d = Pos(b) - at; float dd = d.sqrMagnitude;
                if (dd > r2 * 1.5f || dd < 0.0001f) continue;
                if (b.isGravityBall) b.SetGravityDirection(d.normalized * 8f); else b.Velocity = d.normalized * Mathf.Max(b.Velocity.magnitude, 8f) * 2f; }
            shockNext = now + shockCd; toolFired[0]++; Ring(at, new Color(1f, 0.85f, 0.3f, 0.9f));
        }
        if ((toolMask & 2) != 0 && Input.GetKey(KeyCode.Z))
        {
            vortexActive = true; ringAt = at; vortexHeld += Time.deltaTime;
            for (int i = 0; i < list.Count; i++) { var b = list[i]; if (b == null) continue; Vector2 d = at - Pos(b); float dd = d.sqrMagnitude;
                if (dd > r2 || dd < 0.01f) continue;
                Vector2 tang = new Vector2(-d.y, d.x).normalized; Vector2 want = (tang + d.normalized * 0.35f).normalized;
                if (b.isGravityBall) { b.SetGravityDirection(want * 8f); continue; }
                Vector2 v = b.Velocity; float sp = v.magnitude; if (sp < 0.01f) continue;
                b.Velocity = Vector2.Lerp(v / sp, want, Mathf.Clamp01(8f * Time.deltaTime)).normalized * sp; }
        }
        if ((toolMask & 4) != 0 && Input.GetKeyDown(KeyCode.K) && now >= teleNext)
        {
            var rnd = new System.Random();
            for (int i = 0; i < list.Count; i++) { var b = list[i]; if (b == null) continue;
                Vector2 p = at + UnityEngine.Random.insideUnitCircle * 6f;
                b.simPosition = p; b.lastWrittenPosition = p;
                if (b.rb != null) b.rb.position = p;
                if (b.cachedTransform != null) { var tp = b.cachedTransform.position; b.cachedTransform.position = new Vector3(p.x, p.y, tp.z); } }
            teleNext = now + teleCd; toolFired[2]++; Ring(at, new Color(0.75f, 0.5f, 1f, 0.9f));
        }
        if ((toolMask & 8) != 0 && Input.GetKeyDown(KeyCode.J) && now >= surgeNext)
        {
            int mask = 0;
            for (int i = 0; i < list.Count; i++) { var b = list[i]; if (b == null) continue;
                if ((Pos(b) - at).sqrMagnitude <= r2) mask |= 1 << (int)b.ballColor; }
            if (mask != 0) { surgeMask |= mask; surgeNext = now + surgeCd; toolFired[3]++; Ring(at, new Color(0.4f, 1f, 0.5f, 0.9f)); }
        }
    }
    static Vector2 Pos(Ball b) => b.cachedTransform != null ? (Vector2)b.cachedTransform.position : b.simPosition;
    static void Ring(Vector2 at, Color c) { ringAt = at; ringCol = c; ringUntil = Time.time + 0.6f; }

    void ToolRing()
    {
        if (Event.current.type != EventType.Repaint) return;
        bool flash = Time.time < ringUntil; if (!flash && !vortexActive) return;
        var cam = Camera.main; if (cam == null) return;
        Vector3 c = cam.WorldToScreenPoint(ringAt), e = cam.WorldToScreenPoint(ringAt + Vector2.right * toolRadius);
        float rad = Mathf.Abs(e.x - c.x); if (flash) rad *= 1.3f - 0.5f * (ringUntil - Time.time);
        float cx = c.x, cy = Screen.height - c.y;
        var col = GUI.color; GUI.color = flash ? ringCol : new Color(0.3f, 0.6f, 1f, 0.8f);
        var m = GUI.matrix; GUI.matrix = Matrix4x4.identity;
        for (int i = 0; i < 48; i++) { float a = i * Mathf.PI * 2f / 48f + (vortexActive ? Time.time * 3f : 0f);
            GUI.DrawTexture(new Rect(cx + Mathf.Cos(a) * rad - 2, cy + Mathf.Sin(a) * rad - 2, 4, 4), Texture2D.whiteTexture); }
        GUI.matrix = m; GUI.color = col;
    }

    void MagnetRing()
    {
        if (!magActive || Event.current.type != EventType.Repaint) return;
        var cam = Camera.main; if (cam == null) return;
        Vector3 c = cam.WorldToScreenPoint(magWorld), e = cam.WorldToScreenPoint(magWorld + Vector2.right * magnetRadius);
        float rad = Mathf.Abs(e.x - c.x); float cx = c.x, cy = Screen.height - c.y;
        var col = GUI.color; GUI.color = magRepel ? new Color(1f, 0.45f, 0.35f, 0.8f) : new Color(0.45f, 0.85f, 1f, 0.8f);
        var m = GUI.matrix; GUI.matrix = Matrix4x4.identity;
        for (int i = 0; i < 48; i++)
        {
            float a = i * Mathf.PI * 2f / 48f;
            GUI.DrawTexture(new Rect(cx + Mathf.Cos(a) * rad - 2, cy + Mathf.Sin(a) * rad - 2, 4, 4), Texture2D.whiteTexture);
        }
        GUI.matrix = m; GUI.color = col;
    }

    void OnGUI()
    {
        try { MagnetRing(); ToolRing(); } catch (Exception ex) { LogOnce(ex); }
        try { DoGUI(); }
        catch (Exception ex) { LogOnce(ex); }
    }

    void DoGUI()
    {
        var e = Event.current;
        if (e.type == EventType.KeyDown && e.keyCode == KeyCode.F8) { visible = visible == 1 ? 2 : visible == 2 ? 0 : 1; e.Use(); }
        if (visible == 0) { ReleaseAll(); return; }

        Styles();
        scale = Mathf.Clamp(Mathf.Clamp(Screen.height / 1080f, 0.75f, 2f) * userScale, 0.75f, 2.5f);
        GUI.matrix = Matrix4x4.TRS(Vector3.zero, Quaternion.identity, new Vector3(scale, scale, 1));
        mouseScaled = e.mousePosition;
        if (e.type == EventType.Layout) stale = Time.realtimeSinceStartup - lastBeatTime > 3f;
        float sw = Screen.width / scale, sh = Screen.height / scale;

        if (visible == 1)
        {
            float h = collapsed ? (stale ? 120 : 100) : Mathf.Max(260, Mathf.Min(680, sh - 20));
            win.height = h;
            win.y = Mathf.Min(win.y, Mathf.Max(0, sh - h - 10));
            if (uiCmd != 0) { int c = uiCmd; uiCmd = 0; UiCmd(c); }
            win = GUI.Window(0x4D5033, win, Draw, GUIContent.none, sWin);
            ClampWin();
            bool typing = GUI.GetNameOfFocusedControl() == "mpxSearch" && !collapsed;
            Shield(win.Contains(mouseScaled), typing);
            if (collapsed && (fx.Count > 0 || AnyCombo())) DrawHud(sw);
        }
        else
        {
            Shield(false, false); req[63] = 0; hoverId = -1;
            DrawHud(sw);
        }
        DrawToasts(sw);
    }

    void ClampWin()
    {
        float sw = Screen.width / scale, sh = Screen.height / scale;
        win.x = Mathf.Clamp(win.x, 0, Mathf.Max(0, sw - win.width));
        win.y = Mathf.Clamp(win.y, 0, Mathf.Max(0, sh - win.height - 10));
    }

    void OnDisable() { ReleaseAll(); PlayerPrefs.SetFloat("mpx.x", win.x); PlayerPrefs.SetFloat("mpx.y", win.y); }

    // ------------------------------------------------------------------ HUD strip / toasts / tooltip
    void DrawHud(float sw)
    {
        if (e_isLayoutOnly()) return;
        float w = 260, x = sw - w - 8, y = 8;
        int n = Mathf.Min(5, fx.Count);
        int act = 0; foreach (var c in combos) if (c.active) act++;
        float h = 22 + n * 22 + (act > 0 ? 18 : 0) + 6;
        GUI.DrawTexture(new Rect(x, y, w, h), tHud);
        Fill(new Rect(x, y, 3, h), Gold);
        if (hudSrcBank != bank || hudSrcPps != pps || hudSrcSlots != slotsDisp)
        {
            hudSrcBank = bank; hudSrcPps = pps; hudSrcSlots = slotsDisp;
            hudLine = "<color=#" + HGold + ">" + bank + "</color> px   <color=#99A0AC>+" + pps + "/s</color>" +
                (slotsMax > 0 ? "   <color=#" + (slotsUsed >= slotsMax ? HBad : "99A0AC") + ">slots " + slotsDisp + "</color>" : "");
        }
        GUI.Label(new Rect(x + 10, y + 2, w - 16, 20), hudLine, sHud);
        float yy = y + 22;
        for (int i = 0; i < n; i++)
        {
            var f = fx[i]; var c = KindCol(f.kind);
            GUI.Label(new Rect(x + 10, yy, w - 16, 16), f.Line(Hex(c)), sHud);
            Bar(new Rect(x + 10, yy + 16, w - 16, 3), f.left / f.total, c);
            yy += 22;
        }
        if (act > 0) GUI.Label(new Rect(x + 10, yy, w - 12, 18), "<color=#" + Hex(Gold) + ">" + act + " combo" + (act > 1 ? "s" : "") + " active</color>", sHud);
    }
    bool AnyCombo() { foreach (var c in combos) if (c.active) return true; return false; }
    string hudLine, hudSrcBank, hudSrcPps, hudSrcSlots;
    static bool e_isLayoutOnly() { return Event.current.type == EventType.Layout; }

    void DrawToasts(float sw)
    {
        float now = Time.realtimeSinceStartup;
        for (int i = toasts.Count - 1; i >= 0; i--) if (now - toasts[i].t0 > 4f) toasts.RemoveAt(i);
        if (Event.current.type != EventType.Repaint) return;
        float y = 24;
        var o = GUI.color;
        foreach (var t in toasts)
        {
            float age = now - t.t0;
            float slide = Mathf.SmoothStep(0f, 1f, Mathf.Clamp01(age / 0.25f));
            float alpha = Mathf.Clamp01((4f - age) / 0.5f) * slide;
            var r = new Rect(sw / 2 - 200, y - 50 * (1 - slide), 400, 40);
            GUI.color = new Color(1, 1, 1, alpha);
            GUI.Label(r, t.disp, sToast);
            Fill(new Rect(r.x, r.y, 4, r.height), new Color(t.col.r, t.col.g, t.col.b, alpha));
            y += 46 * slide;
        }
        GUI.color = o;
    }

    GUIContent tipContent; string[] tipContentSrc;
    // Called at the end of Draw on Repaint, in window-local coordinates, so it paints over the window.
    void DrawTip(Vector2 m)
    {
        if (tipContentSrc != tipLines) { tipContentSrc = tipLines; tipContent = new GUIContent(string.Join("\n", tipLines)); }
        var c = tipContent;
        var size = sTip.CalcSize(c);
        float maxW = Mathf.Max(120f, win.width - 16f);
        if (size.x > maxW) size = new Vector2(maxW, sTipWrap.CalcHeight(c, maxW));
        float x = Mathf.Clamp(m.x + 18, 0, Mathf.Max(0, win.width - size.x));
        float y = Mathf.Clamp(m.y + 18, 0, Mathf.Max(0, win.height - size.y));
        GUI.Label(new Rect(x, y, size.x, size.y), c, size.x >= Mathf.Max(120f, win.width - 16f) ? sTipWrap : sTip);
    }

    // ------------------------------------------------------------------ window
    void Draw(int id)
    {
        if (Event.current.type == EventType.Repaint) hoverFrame = -1;
        float now = Time.realtimeSinceStartup;

        // title bar: title left, buttons right, separator under it
        if (Event.current.type == EventType.Repaint) Fill(new Rect(0, 32, win.width, 1), new Color(1f, 0.8f, 0.3f, 0.25f));
        float bx = win.width - 30;
        if (GUI.Button(new Rect(bx, 6, 24, 22), "x", sTab)) { visible = 0; ReleaseAll(); }
        bx -= 28; if (GUI.Button(new Rect(bx, 6, 24, 22), collapsed ? "+" : "-", sTab)) { collapsed = !collapsed; PlayerPrefs.SetInt("mpx.c", collapsed ? 1 : 0); GUIUtility.keyboardControl = 0; }
        bx -= 50; if (GUI.Button(new Rect(bx, 6, 46, 22), SizeLbl(), sTab)) SetScale(userScale >= 1.55f ? 0.8f : userScale + 0.1f);
        bool armed = now - panicArm < 2f;
        bx -= 76; GUI.enabled = !stale;
        if (GUI.Button(new Rect(bx, 6, 72, 22), armed ? ConfirmLbl : "All off", sTab))
        {
            if (armed) { Req(62, 6); panicArm = -100f; } else panicArm = now;
        }
        GUI.enabled = true;
        GUI.Label(new Rect(12, 5, bx - 20, 24), header.Length > 0 ? TitleUp() : "PIXEL PERKS", sTitle);

        // stat strip
        StatStrip(now);

        if (stale) GUILayout.Label("<color=#f07060>Cheat Engine not responding - perks paused</color>", sHead);
        if (collapsed) { EndHover(); GUI.DragWindow(); return; }

        // tabs
        GUILayout.Space(6);
        GUILayout.BeginHorizontal();
        for (int i = 0; i < Tabs.Length; i++)
            if (GUILayout.Button(i == 0 ? loadoutLbl : Tabs[i], tab == i ? sTabOn : sTab)) SelTab(i);
        GUILayout.EndHorizontal();
        if (tab > 0)
        {
            int pg = tab - 1; var labels = tierLabels[pg];
            if (labels.Count > 1 && sub[pg] >= labels.Count) sub[pg] = 1;
            GUILayout.BeginHorizontal();
            for (int i = 0; i < labels.Count; i++)
                if (GUILayout.Button(labels[i], sub[pg] == i ? sTabOn : sTab, GUILayout.Height(22))) { sub[pg] = i; scroll = Vector2.zero; expanded = -1; }
            GUILayout.EndHorizontal();
            GUILayout.BeginHorizontal();
            GUI.SetNextControlName("mpxSearch");
            search = GUILayout.TextField(search ?? "", 40, sField, GUILayout.ExpandWidth(true));
            if (search.Length == 0 && Event.current.type == EventType.Repaint && GUI.GetNameOfFocusedControl() != "mpxSearch")
                GUI.Label(GUILayoutUtility.GetLastRect(), "Search all tiers...", sHint);
            if (search.Length > 0 && GUILayout.Button("x", sTab, GUILayout.Width(26), GUILayout.Height(26))) { search = ""; GUIUtility.keyboardControl = 0; }
            if (GUILayout.Button(ChipLbl[chip], chip != 0 ? sTabOn : sTab, GUILayout.Width(104), GUILayout.Height(26))) { chip = (chip + 1) % Chips.Length; PlayerPrefs.SetInt("mpx.f", chip); }
            GUILayout.EndHorizontal();
        }

        scroll = GUILayout.BeginScrollView(scroll);
        if (tab == 0) DrawLoadout(stale); else DrawRows(tab == 2, stale);
        GUILayout.EndScrollView();

        GUILayout.Label("F8: window / HUD / off   -   drag the title bar to move", sFoot);
        EndHover();
        GUI.DragWindow(new Rect(0, 0, 10000, 28));
    }

    // Commit hover at the end of the window's Repaint pass (window callbacks run after OnGUI's body).
    void EndHover()
    {
        var ev = Event.current;
        if (ev.type != EventType.Repaint) return;
        var m = ev.mousePosition;
        if (collapsed || m.x < 0 || m.y < 0 || m.x > win.width || m.y > win.height) hoverFrame = -1;
        hoverId = hoverFrame;
        // Test hook: an external write of tipTest=id+1 simulates a hover when the mouse is not on a row.
        if (hoverId < 0 && tipTest > 0 && !collapsed) { hoverId = tipTest - 1; m = new Vector2(win.width * 0.5f, 40f); }
        req[63] = hoverId >= 0 ? hoverId + 1 : 0;
        if (hoverId >= 0 && tipId == hoverId && tipLines != null) DrawTip(m);
    }

    void SetScale(float s)
    {
        userScale = Mathf.Clamp(Mathf.Round(s * 10f) / 10f, 0.8f, 1.6f);
        PlayerPrefs.SetFloat("mpx.s", userScale);
        scale = Mathf.Clamp(Mathf.Clamp(Screen.height / 1080f, 0.75f, 2f) * userScale, 0.75f, 2.5f);
        ClampWin();
    }

    const string ConfirmLbl = "<color=#" + HBad + ">Confirm?</color>";
    string titleSrc, titleUp, sizeLbl; float sizeFor = -1f;
    string TitleUp() { if (!ReferenceEquals(titleSrc, header)) { titleSrc = header; titleUp = header.ToUpperInvariant(); } return titleUp; }
    string SizeLbl() { if (sizeFor != userScale) { sizeFor = userScale; sizeLbl = "Size " + Mathf.RoundToInt(userScale * 100f) + "%"; if (userScale == 1f) sizeLbl = "Size"; } return sizeLbl; }

    // Fixed, equal-width cells drawn by rect: no wrapping, nothing pushes the layout around.
    void StatStrip(float now)
    {
        Rect all = GUILayoutUtility.GetRect(10, 46, GUILayout.ExpandWidth(true));
        if (Event.current.type != EventType.Repaint) return;
        int n = slotsMax > 0 ? 6 : 5;
        float gap = 4f, cw = (all.width - gap * (n - 1)) / n;
        float age = now - pulseT;
        Color? bc = null; if (age < 0.6f) bc = Color.Lerp(pulseCol, Color.white, age / 0.6f);
        Rect r = new Rect(all.x, all.y, cw, all.height);
        Cell(r, bank, "BANK", bc);
        if (pulseText != null && age < 1.2f)
        {
            var o = GUI.color; GUI.color = new Color(1, 1, 1, 1 - age / 1.2f);
            GUI.Label(new Rect(r.x, r.y - 22 * (age / 1.2f), r.width, 20), pulseText, sFloat);
            GUI.color = o;
        }
        r.x += cw + gap; Cell(r, leftPx, "PIXELS LEFT", null);
        r.x += cw + gap; Cell(r, pps, "PER SEC", null);
        r.x += cw + gap; Cell(r, cleared, "CLEARED", null);
        if (slotsMax > 0) { r.x += cw + gap; Cell(r, slotsDisp, "SLOTS USED", slotsUsed >= slotsMax ? (Color?)Bad : null); }
        r.x += cw + gap; Cell(r, unlockDisp, "UNLOCKED", null);
    }

    void Cell(Rect r, string v, string l, Color? c)
    {
        GUI.Box(r, GUIContent.none, sStatCard);
        var keep = sStat.normal.textColor;
        if (c.HasValue) sStat.normal.textColor = c.Value;
        GUI.Label(new Rect(r.x + 2, r.y + 4, r.width - 4, 22), v, sStat);
        sStat.normal.textColor = keep;
        GUI.Label(new Rect(r.x + 2, r.y + 27, r.width - 4, 14), l, sStatLbl);
    }

    void SelTab(int i) { tab = i; scroll = Vector2.zero; expanded = -1; GUIUtility.keyboardControl = 0; PlayerPrefs.SetInt("mpx.t", i); }

    void UiCmd(int c)
    {
        if (c >= 1 && c <= 3) SelTab(c - 1);
        else if (c == 10) collapsed = !collapsed;
        else if (c >= 20 && c < 30) scroll.y = (c - 20) * 400f;
        else if (c >= 30 && c <= 33) chip = c - 30;
        else if (c >= 40 && c < 50 && tab > 0) { sub[tab - 1] = c - 40; scroll = Vector2.zero; }
        else if (c == 50) { win.x = Screen.width / scale - win.width - 200; win.y = 60; ClampWin(); }
        else if (c == 999) expanded = -1;
        else if (c >= 1000) expanded = c - 1000;
    }

    bool Match(Row r)
    {
        switch (chip)
        {
            case 1: if (!r.on && !r.running) return false; break;
            case 2: if (!(r.canUnlock || r.canRank || (r.hasProg && r.prog >= 1f))) return false; break;
            case 3: if (!r.locked) return false; break;
        }
        if (string.IsNullOrEmpty(search)) return true;
        return Has(r.title, search) || Has(r.desc, search) || Has(r.group, search);
    }
    static bool Has(string s, string q) { return s != null && s.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0; }

    // One tier at a time (sub-tab); search or "All" spans every tier with group headers.
    void DrawRows(bool shop, bool stale)
    {
        int pg = shop ? 1 : 0; var names = tierNames[pg];
        bool searching = !string.IsNullOrEmpty(search);
        string only = !searching && sub[pg] > 0 && sub[pg] - 1 < names.Count ? names[sub[pg] - 1] : null;
        if (only != null)
        {
            Grp g; groups.TryGetValue(only, out g);
            if (g != null && g.locked) NextTier(g, shop);
        }
        string group = null; int shown = 0;
        for (int i = 0; i < rows.Count; i++)
        {
            var r = rows[i];
            if (r.buy != shop) continue;
            if (only != null && (r.group ?? "") != only) continue;
            if (!Match(r)) continue;
            if (only == null && r.group != group) { group = r.group; GUILayout.Label(GroupCap(group), sGroup); }
            shown++;
            Card(r, stale);
        }
        if (shown == 0) GUILayout.Label(chip != 0 || searching ? "Nothing matches the filter." : "Nothing here yet.", sDesc);
    }
    readonly Dictionary<string, string> capCache = new Dictionary<string, string>();
    string GroupCap(string g)
    {
        g = g ?? ""; string c; if (capCache.TryGetValue(g, out c)) return c;
        c = g.ToUpperInvariant(); capCache[g] = c; return c;
    }

    void NextTier(Grp g, bool shop)
    {
        GUILayout.BeginVertical(sCardLock);
        GUILayout.BeginHorizontal();
        GUILayout.Label("<color=#C8CDD8>Tier locked</color>", sName);
        GUILayout.FlexibleSpace();
        GUILayout.Label(g.count + " perks", sStatus);
        GUILayout.EndHorizontal();
        GUILayout.Label(g.need, sDesc);
        Bar(GUILayoutUtility.GetRect(10, 3, GUILayout.ExpandWidth(true)), g.prog, Gold);
        GUILayout.EndVertical();
    }

    static readonly string[] Roman = { "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X" };
    const string ComboTag = "<color=#" + HGold + ">COMBO</color>", InsuredTag = "<color=#" + HGrey + ">INSURED</color>";
    const string ArrOpen = "<color=#8A909C>v</color>", ArrShut = "<color=#8A909C>></color>";

    // Compact by default: one line (arrow, title, badges, short status, primary button).
    // Click anywhere on the card except the button to expand description / progress / rank row.
    void Card(Row r, bool stale)
    {
        bool contract = r.id == 31, open = expanded == r.id;
        GUILayout.BeginVertical(r.locked ? sCardCL : (r.on || r.running ? sCardCOn : sCardC));
        GUILayout.BeginHorizontal();
        GUILayout.Label(open ? ArrOpen : ArrShut, sPip, GUILayout.Width(12));
        GUILayout.Label(r.titleDisp, sName);
        if (r.pips != null) GUILayout.Label(r.pips, sPip);
        if (r.combo) GUILayout.Label(ComboTag, sPip);
        if (r.insured) GUILayout.Label(InsuredTag, sPip);
        GUILayout.FlexibleSpace();
        if (!r.locked && !string.IsNullOrEmpty(r.status)) GUILayout.Label(r.status, sStatus, GUILayout.MaxWidth(150));
        else if (r.locked && r.hasProg && r.prog < 1f) GUILayout.Label(r.progPct, sStatus, GUILayout.MaxWidth(150));
        Primary(r, contract, stale);
        GUILayout.EndHorizontal();
        if (open)
        {
            GUILayout.Label(r.desc, sDesc);
            if (r.hasProg) Bar(GUILayoutUtility.GetRect(10, 3, GUILayout.ExpandWidth(true)), r.prog, r.prog >= 1f ? Ok : Gold);
            if (r.excludeDisp != null) GUILayout.Label(r.excludeDisp, sSmall);
            if (r.locked) GUILayout.Label(r.lockDisp, sDesc);
            if (!r.locked && r.rank >= 1 && r.rank < r.maxRank)
            {
                GUILayout.BeginHorizontal();
                GUILayout.Label(r.rankText, sSmall);
                GUILayout.FlexibleSpace();
                GUI.enabled = !stale;
                if (GUILayout.Button("Rank+", r.canRank ? sBtnOn : sBtnDim, GUILayout.Width(64))) Req(r.id, 4);
                GUI.enabled = true;
                GUILayout.EndHorizontal();
            }
            else if (!r.locked && r.rank == r.maxRank && !string.IsNullOrEmpty(r.rankText)) GUILayout.Label(r.rankText, sSmall);
        }
        GUILayout.EndVertical();

        var ev = Event.current;
        if (ev.type == EventType.Repaint)
        {
            var rect = GUILayoutUtility.GetLastRect();
            if (r.canUnlock || (!r.locked && r.hasProg && r.prog >= 1f)) Outline(rect, Gold);
            if (rect.Contains(ev.mousePosition)) hoverFrame = r.id;
        }
        else if (ev.type == EventType.MouseDown && ev.button == 0 && GUILayoutUtility.GetLastRect().Contains(ev.mousePosition))
        { expanded = open ? -1 : r.id; ev.Use(); }
    }

    void Primary(Row r, bool contract, bool stale)
    {
        GUI.enabled = !stale;
        if (r.locked)
        {
            GUI.enabled = !stale && r.canUnlock;
            if (GUILayout.Button(r.canUnlock ? "Unlock" : "Locked", r.canUnlock ? sBtnOn : sBtnDim, GUILayout.Width(72))) Req(r.id, 3);
        }
        else if (contract && r.offer) { if (GUILayout.Button("Accept", sBtnOn, GUILayout.Width(72))) Req(r.id, 2); }
        else if (contract && r.running) { if (GUILayout.Button("Abandon", sBtn, GUILayout.Width(72))) Req(r.id, 5); }
        else if (r.buy) { if (GUILayout.Button("Buy", sBtn, GUILayout.Width(72))) Req(r.id, 2); }
        else
        {
            bool full = !r.on && r.slotFull;
            if (GUILayout.Button(r.on ? "ON" : full ? "Full" : "OFF", r.on ? sBtnOn : full ? sBtnDim : sBtn, GUILayout.Width(72))) Req(r.id, 1);
        }
        GUI.enabled = true;
    }

    // At-a-glance: equipped perks, timed effects, combos, contract.
    void DrawLoadout(bool stale)
    {
        GUILayout.Label(slotsMax > 0 ? slotHead : "EQUIPPED", sGroup);
        int n = 0;
        foreach (var r in rows) if (r.on && !r.buy && r.id != 31) { Card(r, stale); n++; }
        if (n == 0) GUILayout.Label("Nothing equipped. Turn perks on from the Perks tab.", sDesc);

        foreach (var r in rows)
            if (r.id == 31 && (r.running || r.offer)) { GUILayout.Label("CONTRACT", sGroup); Card(r, stale); }

        if (fx.Count > 0)
        {
            GUILayout.Label("TIMED EFFECTS", sGroup);
            foreach (var f in fx)
            {
                var c = KindCol(f.kind);
                GUILayout.BeginVertical(sCardC);
                GUILayout.BeginHorizontal();
                GUILayout.Label(f.Line(Hex(c)), sName); GUILayout.FlexibleSpace();
                GUILayout.Label(f.kind, sStatus);
                GUILayout.EndHorizontal();
                Bar(GUILayoutUtility.GetRect(10, 4, GUILayout.ExpandWidth(true)), f.left / f.total, c);
                GUILayout.EndVertical();
            }
        }

        int act = 0; foreach (var c in combos) if (c.active) act++;
        if (act > 0)
        {
            GUILayout.Label("ACTIVE COMBOS", sGroup);
            foreach (var c in combos)
                if (c.active)
                {
                    GUILayout.BeginVertical(sCardCOn);
                    GUILayout.Label("<color=#" + HGold + ">" + c.title + "</color>", sName);
                    GUILayout.Label(c.desc, sSmallWrap);
                    GUILayout.EndVertical();
                }
        }
        if (combos.Count > act) GUILayout.Label(comboHint, sSmall);
    }
    string slotHead { get { if (slotHeadFor != slotsDisp) { slotHeadFor = slotsDisp; slotHeadS = "EQUIPPED  " + slotsDisp + " SLOTS"; } return slotHeadS; } }
    string slotHeadFor, slotHeadS;
    string comboHint { get { int k = combos.Count; if (k != comboHintFor) { comboHintFor = k; comboHintS = "Combos: equip the right perks together to activate (" + k + " known)."; } return comboHintS; } }
    int comboHintFor = -1; string comboHintS;
}
