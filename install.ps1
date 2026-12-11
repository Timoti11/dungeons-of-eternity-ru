# Установщик русификатора Dungeons of Eternity.
# Что делает: находит игру, показывает окно установщика и по кнопке «Установить» берёт её собственный
# файл DoE_Data\data.unity3d и собирает из него новый, в который вписан русский текст из папки
# translation и буквы из папки fonts (недостающие Ё Ъ Э и исправленную М). Если поставить галочку
# «Создать копию для отката», оригинал останется рядом как data.unity3d.bak, и кнопка
# «Вернуть оригинал» вернёт его на место. Без копии оригинал возвращается через Steam.
# Русский занимает место украинского: в настройках игры пункт «Українська» станет «Русский».
# Чего не делает: не выходит в интернет, ничего не скачивает, не запускает сторонних программ,
# не требует прав администратора, ничего не пишет в реестр, не добавляет автозапуск.
# Единственное, что запускается, — компилятор C#, встроенный в Windows (.NET Framework):
# через него PowerShell собирает код из раздела 2.
param([string]$GameDir = "", [switch]$NoWindow, [switch]$Restore, [switch]$Backup, [switch]$SelfTest)
$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$rel = "DoE_Data\data.unity3d"

# Есть ли в папке файл игры
function Test-Game([string]$dir) {
    if (-not $dir) { return $false }
    return Test-Path -LiteralPath (Join-Path $dir $rel)
}

# Поиск игры в Steam: путь к Steam берётся из реестра (только чтение),
# список библиотек из libraryfolders.vdf, имя папки игры из appmanifest_3189340.acf
function Find-SteamGame {
    $roots = @()
    foreach ($key in @(@("HKCU:\Software\Valve\Steam", "SteamPath"), @("HKLM:\SOFTWARE\WOW6432Node\Valve\Steam", "InstallPath"), @("HKLM:\SOFTWARE\Valve\Steam", "InstallPath"))) {
        try { $v = (Get-ItemProperty -LiteralPath $key[0] -Name $key[1] -ErrorAction Stop).($key[1]); if ($v) { $roots += ($v -replace "/", "\") } } catch {}
    }
    if (${env:ProgramFiles(x86)}) { $roots += (Join-Path ${env:ProgramFiles(x86)} "Steam") }
    $libs = @()
    foreach ($r in $roots) {
        $libs += $r
        $vdf = Join-Path $r "steamapps\libraryfolders.vdf"
        if (Test-Path -LiteralPath $vdf) {
            foreach ($m in [regex]::Matches((Get-Content -Raw -Encoding UTF8 -LiteralPath $vdf), '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace "\\\\", "\") }
        }
    }
    foreach ($lib in ($libs | Select-Object -Unique)) {
        $acf = Join-Path $lib "steamapps\appmanifest_3189340.acf"
        $name = "Dungeons of Eternity"
        if (Test-Path -LiteralPath $acf) {
            $m = [regex]::Match((Get-Content -Raw -Encoding UTF8 -LiteralPath $acf), '"installdir"\s+"([^"]+)"')
            if ($m.Success) { $name = $m.Groups[1].Value }
        }
        $dir = Join-Path $lib (Join-Path "steamapps\common" $name)
        if (Test-Game $dir) { return (Get-Item -LiteralPath $dir).FullName }
    }
    return ""
}

# 1. Папка игры: параметр, потом выше по папкам от установщика, потом Steam.
#    Найденный путь только подставляется в окно: ничего не меняется, пока не нажата кнопка.
#    Режим без окна (-NoWindow) работает только с явно указанной папкой.
$explicit = [bool]$GameDir
if ($NoWindow -and -not (Test-Game $GameDir)) {
    Write-Host "Для режима без окна укажи папку игры: install.ps1 -NoWindow -GameDir ""путь к папке Dungeons of Eternity"""
    exit 1
}
if (-not $explicit) {
    $d = Get-Item -LiteralPath $here
    while ($d) {
        if (Test-Game $d.FullName) { $GameDir = $d.FullName; break }
        $d = $d.Parent
    }
    if (-not (Test-Game $GameDir)) { $GameDir = Find-SteamGame }
}

# 2. Код установщика. Это C#: PowerShell собирает его встроенным в Windows компилятором .NET
#    (команда Add-Type в разделе 3). Временные файлы сборки появляются в папке TEMP и сразу
#    удаляются, готовый код живёт только в памяти до конца установки.
#    Работает только с папкой DoE_Data в папке игры, больше ничего не трогает.
$source = @'
// Ядро установщика и его окно. Работает только с папкой DoE_Data в папке игры.
// Читает архив игры data.unity3d, вписывает русский текст в таблицу строк украинского языка,
// добавляет в три шрифта шесть недостающих букв и собирает новый архив: старые блоки
// переносятся как есть, заново пишутся только блоки с правками.
using System;
using System.IO;
using System.Text;
using System.Threading;
using System.Diagnostics;
using System.Drawing;
using System.Windows.Forms;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Web.Script.Serialization;

namespace DoeRu
{
class DoeGlyph { public int Unicode; public int CellW; public int CellH; public float W; public float H; public float BX; public float BY; public float Adv; public byte[] Data; }
class DoeFont { public string Name; public int CellPad; public List<DoeGlyph> Glyphs = new List<DoeGlyph>(); }
class DoeResult { public int Translated; public int Fallback; public int Unknown; public int Grammar; public int GrammarMissing; public long NewSize; }

public static class Patcher
{
    const int BS = 131072;
    public static Action<string> Log;
    public static Action<int, int> Progress;
    static void Say(string s) { if (Log != null) Log(s); }
    static void Prog(int v, int max) { if (Progress != null) Progress(v, max); }

    // ---------- чтение чисел
    static int I32(byte[] d, int p) { return d[p] | (d[p + 1] << 8) | (d[p + 2] << 16) | (d[p + 3] << 24); }
    static uint U32(byte[] d, int p) { return (uint)I32(d, p); }
    static long I64(byte[] d, int p) { return (long)U32(d, p) | ((long)U32(d, p + 4) << 32); }
    static uint BU32(byte[] d, int p) { return ((uint)d[p] << 24) | ((uint)d[p + 1] << 16) | ((uint)d[p + 2] << 8) | d[p + 3]; }
    static long BI64(byte[] d, int p) { return ((long)BU32(d, p) << 32) | BU32(d, p + 4); }
    static void W32(byte[] d, int p, int v) { d[p] = (byte)v; d[p + 1] = (byte)(v >> 8); d[p + 2] = (byte)(v >> 16); d[p + 3] = (byte)(v >> 24); }
    static void W64(byte[] d, int p, long v) { W32(d, p, (int)v); W32(d, p + 4, (int)(v >> 32)); }
    static void WB32(Stream s, uint v) { s.WriteByte((byte)(v >> 24)); s.WriteByte((byte)(v >> 16)); s.WriteByte((byte)(v >> 8)); s.WriteByte((byte)v); }
    static void WB64(Stream s, long v) { WB32(s, (uint)(v >> 32)); WB32(s, (uint)v); }
    static void WBE64(byte[] d, int p, long v) { for (int i = 0; i < 8; i++) d[p + i] = (byte)(v >> (56 - 8 * i)); }
    static int A4(int n) { return (n + 3) & ~3; }

    // ---------- распаковка LZ4 (обычный блочный формат)
    static void Lz4(byte[] src, int sp, int send, byte[] dst, int dlen)
    {
        int dp = 0;
        while (sp < send)
        {
            int token = src[sp++];
            int lit = token >> 4;
            if (lit == 15) { int x; do { x = src[sp++]; lit += x; } while (x == 255); }
            Buffer.BlockCopy(src, sp, dst, dp, lit); sp += lit; dp += lit;
            if (sp >= send) break;
            int off = src[sp] | (src[sp + 1] << 8); sp += 2;
            int ml = token & 15;
            if (ml == 15) { int x; do { x = src[sp++]; ml += x; } while (x == 255); }
            ml += 4;
            int mp = dp - off;
            if (off == 0 || mp < 0) throw new InvalidDataException("Повреждённый блок LZ4");
            if (off >= ml) { Buffer.BlockCopy(dst, mp, dst, dp, ml); dp += ml; }
            else { for (int i = 0; i < ml; i++) dst[dp++] = dst[mp++]; }
        }
        if (dp != dlen) throw new InvalidDataException("Блок LZ4 распаковался не в тот размер");
    }

    // Сжатие LZ4 (простой жадный вариант). Нужен только для таблицы блоков в заголовке архива:
    // движок не принимает её, если «сжатый» размер не меньше исходного.
    static byte[] Lz4Compress(byte[] src)
    {
        int n = src.Length; var o = new MemoryStream(n / 2 + 64);
        int[] table = new int[1 << 16]; for (int i = 0; i < table.Length; i++) table[i] = -1;
        int anchor = 0, ip = 0, mfLimit = n - 12, matchLimit = n - 5;
        while (ip < mfLimit)
        {
            uint seq = (uint)(src[ip] | (src[ip + 1] << 8) | (src[ip + 2] << 16) | (src[ip + 3] << 24));
            int h = (int)((seq * 2654435761u) >> 16);
            int r = table[h]; table[h] = ip;
            if (r >= 0 && ip - r < 65536 && src[r] == src[ip] && src[r + 1] == src[ip + 1] && src[r + 2] == src[ip + 2] && src[r + 3] == src[ip + 3])
            {
                int ml = 4; while (ip + ml < matchLimit && src[r + ml] == src[ip + ml]) ml++;
                int lit = ip - anchor;
                o.WriteByte((byte)((Math.Min(lit, 15) << 4) | Math.Min(ml - 4, 15)));
                if (lit >= 15) { int x = lit - 15; while (x >= 255) { o.WriteByte(255); x -= 255; } o.WriteByte((byte)x); }
                o.Write(src, anchor, lit);
                int off = ip - r; o.WriteByte((byte)off); o.WriteByte((byte)(off >> 8));
                if (ml - 4 >= 15) { int x = ml - 4 - 15; while (x >= 255) { o.WriteByte(255); x -= 255; } o.WriteByte((byte)x); }
                ip += ml; anchor = ip;
            }
            else ip++;
        }
        int last = n - anchor;
        o.WriteByte((byte)(Math.Min(last, 15) << 4));
        if (last >= 15) { int x = last - 15; while (x >= 255) { o.WriteByte(255); x -= 255; } o.WriteByte((byte)x); }
        o.Write(src, anchor, last);
        return o.ToArray();
    }

    class Node { public long Offset; public long Size; public uint Flags; public string Path; }

    // ---------- архив UnityFS
    class Bundle : IDisposable
    {
        public FileStream F; public uint Version; public uint Flags; public string Ver5; public string Rev;
        public byte[] Hash = new byte[16];
        public int NB; public long[] BC; public uint[] BUS; public uint[] BCS; public ushort[] BF; public long TotalU;
        public List<Node> Nodes = new List<Node>();
        int ci = -1; byte[] cu = new byte[BS]; byte[] cc = new byte[BS * 2];

        public Bundle(string path)
        {
            F = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16);
            byte[] h = new byte[512]; F.Read(h, 0, h.Length);
            if (Encoding.ASCII.GetString(h, 0, 7) != "UnityFS") throw new InvalidDataException("Это не файл UnityFS");
            int p = 8; Version = BU32(h, p); p += 4;
            int e = Array.IndexOf(h, (byte)0, p); Ver5 = Encoding.ASCII.GetString(h, p, e - p); p = e + 1;
            e = Array.IndexOf(h, (byte)0, p); Rev = Encoding.ASCII.GetString(h, p, e - p); p = e + 1;
            p += 8; uint cbs = BU32(h, p); uint ubs = BU32(h, p + 4); Flags = BU32(h, p + 8); p += 12;
            if (Version >= 7) p = (p + 15) & ~15;
            if ((Flags & 0x80) != 0) throw new InvalidDataException("Неожиданный формат архива (флаг 0x80)");
            byte[] raw = new byte[cbs]; F.Position = p;
            for (int got = 0; got < raw.Length; ) { int r = F.Read(raw, got, raw.Length - got); if (r <= 0) throw new EndOfStreamException(); got += r; }
            p += (int)cbs;
            byte[] bi; int ct = (int)(Flags & 0x3f);
            if (ct == 2 || ct == 3) { bi = new byte[ubs]; Lz4(raw, 0, raw.Length, bi, bi.Length); }
            else if (ct == 0) bi = raw;
            else throw new InvalidDataException("Неожиданное сжатие таблицы блоков");
            if ((Flags & 0x200) != 0) p = (p + 15) & ~15;
            long co = p;
            Buffer.BlockCopy(bi, 0, Hash, 0, 16);
            int q = 16; NB = (int)BU32(bi, q); q += 4;
            BC = new long[NB]; BUS = new uint[NB]; BCS = new uint[NB]; BF = new ushort[NB];
            for (int i = 0; i < NB; i++)
            {
                BUS[i] = BU32(bi, q); BCS[i] = BU32(bi, q + 4); BF[i] = (ushort)((bi[q + 8] << 8) | bi[q + 9]); q += 10;
                BC[i] = co; co += BCS[i]; TotalU += BUS[i];
                if (i < NB - 1 && BUS[i] != BS) throw new InvalidDataException("Неожиданный размер блока в архиве");
            }
            int nn = (int)BU32(bi, q); q += 4;
            for (int i = 0; i < nn; i++)
            {
                var n = new Node(); n.Offset = BI64(bi, q); n.Size = BI64(bi, q + 8); n.Flags = BU32(bi, q + 16); q += 20;
                int z = Array.IndexOf(bi, (byte)0, q); n.Path = Encoding.UTF8.GetString(bi, q, z - q); q = z + 1;
                Nodes.Add(n);
            }
        }
        public Node Find(string path)
        {
            foreach (var n in Nodes) if (n.Path == path) return n;
            throw new InvalidDataException("В архиве нет раздела " + path + ". Похоже, игра обновилась и установщик надо обновить.");
        }
        void Load(int i)
        {
            if (i == ci) return;
            F.Position = BC[i]; int c = (int)BCS[i]; int u = (int)BUS[i];
            int got = 0; while (got < c) { int r = F.Read(cc, got, c - got); if (r <= 0) throw new EndOfStreamException(); got += r; }
            int ct = BF[i] & 0x3f;
            if (ct == 0) Buffer.BlockCopy(cc, 0, cu, 0, u);
            else if (ct == 2 || ct == 3) Lz4(cc, 0, c, cu, u);
            else throw new InvalidDataException("Неожиданное сжатие блока");
            ci = i;
        }
        public void Read(long off, byte[] dst, int dp, int len)
        {
            while (len > 0)
            {
                int i = (int)(off / BS); int inner = (int)(off - (long)i * BS);
                Load(i);
                int n = Math.Min(len, (int)BUS[i] - inner);
                if (n <= 0) throw new EndOfStreamException();
                Buffer.BlockCopy(cu, inner, dst, dp, n); off += n; dp += n; len -= n;
            }
        }
        public byte[] Read(long off, int len) { byte[] r = new byte[len]; Read(off, r, 0, len); return r; }
        public void Dispose() { if (F != null) F.Dispose(); }
    }

    // ---------- файл ассетов Unity внутри архива: таблица объектов
    class SFile
    {
        public Bundle B; public Node N; public long DataOffset; public int Count;
        public long[] Start; public uint[] Size; public int[] Cls; public int[] EntryPos;
        public SFile(Bundle b, Node n)
        {
            B = b; N = n;
            byte[] h = b.Read(n.Offset, 48);
            uint ver = BU32(h, 8);
            if (ver != 22 || h[16] != 0) throw new InvalidDataException("Неожиданная версия файла ассетов (" + ver + "). Похоже, игра обновилась.");
            int metaSize = (int)BU32(h, 20); DataOffset = BI64(h, 32);
            byte[] m = b.Read(n.Offset + 48, metaSize);
            int p = Array.IndexOf(m, (byte)0, 0) + 1; p += 4;
            if (m[p++] != 0) throw new InvalidDataException("Неожиданный формат: файл с деревом типов");
            int tc = I32(m, p); p += 4; int[] tcls = new int[tc];
            for (int i = 0; i < tc; i++)
            {
                int cls = I32(m, p); p += 4; p += 1; p += 2;
                if (cls == 114) p += 16;
                p += 16; tcls[i] = cls;
            }
            Count = I32(m, p); p += 4;
            Start = new long[Count]; Size = new uint[Count]; Cls = new int[Count]; EntryPos = new int[Count];
            for (int i = 0; i < Count; i++)
            {
                p = A4(p); p += 8;
                EntryPos[i] = 48 + p; Start[i] = I64(m, p); Size[i] = U32(m, p + 8); int t = I32(m, p + 12); p += 16;
                Cls[i] = (t >= 0 && t < tc) ? tcls[t] : -1;
            }
        }
        public long Abs(int i) { return N.Offset + DataOffset + Start[i]; }
        public byte[] Obj(int i) { return B.Read(Abs(i), (int)Size[i]); }
        // имена объектов нужного класса: у MonoBehaviour имя лежит со сдвигом 28, у остальных с нуля
        public Dictionary<string, List<int>> Names(int cls, uint minSize, int nameOff, Func<string, bool> want)
        {
            var r = new Dictionary<string, List<int>>(); byte[] t = new byte[4]; byte[] nb = new byte[96];
            for (int i = 0; i < Count; i++)
            {
                if (Cls[i] != cls || Size[i] < minSize || Size[i] < nameOff + 8) continue;
                long a = Abs(i) + nameOff; B.Read(a, t, 0, 4); int len = I32(t, 0);
                if (len <= 0 || len > 90 || len + nameOff + 4 > Size[i]) continue;
                B.Read(a + 4, nb, 0, len); string s = Encoding.UTF8.GetString(nb, 0, len);
                if (!want(s)) continue;
                if (!r.ContainsKey(s)) r[s] = new List<int>();
                r[s].Add(i);
            }
            return r;
        }
    }

    // новые версии объектов дописываются в конец файла ассетов, в таблице меняются только адрес и размер
    class Appender
    {
        public SFile S; public MemoryStream Data = new MemoryStream(); public SortedDictionary<long, byte[]> Edits;
        public Appender(SFile s, SortedDictionary<long, byte[]> edits) { S = s; Edits = edits; }
        public void Add(int obj, byte[] payload)
        {
            long pos = S.N.Size + Data.Length;
            while ((pos & 15) != 0) { Data.WriteByte(0); pos++; }
            Data.Write(payload, 0, payload.Length);
            byte[] e = new byte[12]; W64(e, 0, pos - S.DataOffset); W32(e, 8, payload.Length);
            Edits[S.N.Offset + S.EntryPos[obj]] = e;
        }
        public void Finish()
        {
            if (Data.Length == 0) return;
            byte[] e = new byte[8]; WBE64(e, 0, S.N.Size + Data.Length);
            Edits[S.N.Offset + 24] = e;
        }
    }

    static int IndexOf(byte[] hay, byte[] needle, int start)
    {
        int last = hay.Length - needle.Length;
        for (int i = start; i <= last; i++)
        {
            if (hay[i] != needle[0]) continue;
            int k = 1; while (k < needle.Length && hay[i + k] == needle[k]) k++;
            if (k == needle.Length) return i;
        }
        return -1;
    }

    // ---------- таблица строк языка: заголовок, имя, номер языка, массив ключей, массив значений
    static void ParseLang(byte[] d, List<string> keys, List<string> vals, out int valsPos)
    {
        int p = 28; int n = I32(d, p); p += 4 + A4(n); p += 4;
        p = ReadStrings(d, p, keys); valsPos = p; ReadStrings(d, p, vals);
        if (keys.Count != vals.Count) throw new InvalidDataException("Таблица строк устроена не так, как ожидалось");
    }
    static int ReadStrings(byte[] d, int p, List<string> list)
    {
        int c = I32(d, p); p += 4;
        for (int i = 0; i < c; i++) { int n = I32(d, p); p += 4; list.Add(Encoding.UTF8.GetString(d, p, n)); p += A4(n); }
        return p;
    }
    static byte[] BuildLang(byte[] d, int valsPos, List<string> vals)
    {
        var ms = new MemoryStream(d.Length + 4096);
        ms.Write(d, 0, valsPos);
        byte[] t = new byte[4]; W32(t, 0, vals.Count); ms.Write(t, 0, 4);
        foreach (string v in vals)
        {
            byte[] sb = Encoding.UTF8.GetBytes(v); W32(t, 0, sb.Length); ms.Write(t, 0, 4); ms.Write(sb, 0, sb.Length);
            for (int k = sb.Length; (k & 3) != 0; k++) ms.WriteByte(0);
        }
        return ms.ToArray();
    }

    // ---------- шрифт TextMeshPro: поиск таблиц глифов (52 байта на запись) и символов (16 байт)
    static bool FindTables(byte[] d, out int gPos, out int gCount, out int cPos, out int cCount)
    {
        gPos = gCount = cPos = cCount = 0;
        for (int p = 8; p + 36 < d.Length; p += 4)
        {
            if (I32(d, p) != 1 || U32(d, p + 12) != 0x3f800000u) continue;
            int c = I32(d, p - 4);
            if (c < 20 || c > 20000 || p + 16L * c > d.Length) continue;
            if (I32(d, p + 16) != 1 || U32(d, p + 28) != 0x3f800000u) continue;
            cPos = p - 4; cCount = c;
            for (int g = 20000; g > 0; g--)
            {
                int s = cPos - 52 * g - 4;
                if (s >= 0 && I32(d, s) == g) { gPos = s; gCount = g; return true; }
            }
        }
        return false;
    }
    static int CharIndex(byte[] d, int cPos, int cCount, int unicode)   // номер записи буквы в таблице символов или -1
    {
        for (int i = 0; i < cCount; i++) if (I32(d, cPos + 4 + 16 * i + 4) == unicode) return i;
        return -1;
    }

    static void PatchFont(Bundle b, SFile sa, DoeFont f, Appender app, Dictionary<string, List<int>> monos, Dictionary<string, List<int>> texs, Dictionary<string, List<int>> mats)
    {
        if (!monos.ContainsKey(f.Name) || !texs.ContainsKey(f.Name + " Atlas")) throw new InvalidDataException("В игре нет шрифта " + f.Name + ". Похоже, игра обновилась и установщик надо обновить.");
        int fi = monos[f.Name][0]; byte[] d = sa.Obj(fi);
        int gPos, gCount, cPos, cCount;
        if (!FindTables(d, out gPos, out gCount, out cPos, out cCount)) throw new InvalidDataException("Не разобрал шрифт " + f.Name);
        if (CharIndex(d, cPos, cCount, 0x451) >= 0) return;   // буквы уже добавлены при прошлой установке

        // текстура атласа: сейчас пиксели лежат в .resS, новая версия хранит их внутри объекта
        int ti = texs[f.Name + " Atlas"][0]; byte[] td = sa.Obj(ti);
        int tp = 4 + A4(I32(td, 0));
        int W = I32(td, tp + 8), H = I32(td, tp + 12), fmt = I32(td, tp + 24), mips = I32(td, tp + 28);
        int pl = -1, plPos = -1;
        for (int L = 1; L < 120; L++) { int pos = td.Length - A4(L) - 4; if (pos > tp && I32(td, pos) == L) { pl = L; plPos = pos; } }
        if (pl < 0) throw new InvalidDataException("Не разобрал текстуру шрифта " + f.Name);
        string spath = Encoding.UTF8.GetString(td, plPos + 4, pl);
        uint ssize = U32(td, plPos - 4); long soff = I64(td, plPos - 12); int imgPos = plPos - 16;
        if (fmt != 1 || mips != 1 || ssize != (uint)(W * H) || I32(td, imgPos) != 0) throw new InvalidDataException("Текстура шрифта " + f.Name + " в неожиданном формате");
        int slash = spath.LastIndexOf('/'); if (slash >= 0) spath = spath.Substring(slash + 1);
        byte[] old = b.Read(b.Find(spath).Offset + soff, (int)ssize);

        // новые буквы встают в полосу над старым атласом
        int x = 2, maxH = 0; int y0 = H + 2; int P = f.CellPad;
        int[] gx = new int[f.Glyphs.Count];
        for (int i = 0; i < f.Glyphs.Count; i++)
        {
            DoeGlyph g = f.Glyphs[i];
            if (g.Data.Length != g.CellW * g.CellH) throw new InvalidDataException("Битые данные буквы в fonts для " + f.Name);
            gx[i] = x; x += g.CellW + 2; if (g.CellH > maxH) maxH = g.CellH;
        }
        if (x > W) throw new InvalidDataException("Буквы не влезли в атлас " + f.Name);
        int newH = H + maxH + 4;
        byte[] pix = new byte[W * newH];
        Buffer.BlockCopy(old, 0, pix, 0, old.Length);
        for (int i = 0; i < f.Glyphs.Count; i++)
        {
            DoeGlyph g = f.Glyphs[i];
            for (int r = 0; r < g.CellH; r++) Buffer.BlockCopy(g.Data, r * g.CellW, pix, (y0 + r) * W + gx[i], g.CellW);
        }
        var tm = new MemoryStream(pix.Length + td.Length + 64);
        byte[] head = new byte[imgPos]; Buffer.BlockCopy(td, 0, head, 0, imgPos);
        W32(head, tp + 12, newH); W32(head, tp + 16, pix.Length);
        tm.Write(head, 0, head.Length);
        byte[] t4 = new byte[4]; W32(t4, 0, pix.Length); tm.Write(t4, 0, 4); tm.Write(pix, 0, pix.Length);
        while ((tm.Length & 3) != 0) tm.WriteByte(0);
        tm.Write(new byte[16], 0, 16);
        app.Add(ti, tm.ToArray());

        // новый объект шрифта: глифы в конец таблицы, новым буквам запись символа, старым (М, м) только номер глифа
        uint maxIdx = 0;
        for (int i = 0; i < gCount; i++) { uint ix = U32(d, gPos + 4 + 52 * i); if (ix > maxIdx) maxIdx = ix; }
        int gEnd = gPos + 4 + 52 * gCount; int cEnd = cPos + 4 + 16 * cCount; int n = f.Glyphs.Count;
        int[] have = new int[n]; int na = 0; for (int i = 0; i < n; i++) { have[i] = CharIndex(d, cPos, cCount, f.Glyphs[i].Unicode); if (have[i] < 0) na++; } byte[] nd = new byte[d.Length + 52 * n + 16 * na];
        Buffer.BlockCopy(d, 0, nd, 0, gEnd);
        W32(nd, gPos, gCount + n);
        int o = gEnd;
        for (int i = 0; i < n; i++)
        {
            DoeGlyph g = f.Glyphs[i];
            W32(nd, o, (int)(maxIdx + 1 + i));
            Buffer.BlockCopy(BitConverter.GetBytes(g.W), 0, nd, o + 4, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(g.H), 0, nd, o + 8, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(g.BX), 0, nd, o + 12, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(g.BY), 0, nd, o + 16, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(g.Adv), 0, nd, o + 20, 4);
            W32(nd, o + 24, gx[i] + P); W32(nd, o + 28, y0 + P); W32(nd, o + 32, g.CellW - 2 * P); W32(nd, o + 36, g.CellH - 2 * P);
            Buffer.BlockCopy(BitConverter.GetBytes(1.0f), 0, nd, o + 40, 4);
            o += 52;
        }
        Buffer.BlockCopy(d, gEnd, nd, o, cEnd - gEnd);
        int cPos2 = o + (cPos - gEnd); W32(nd, cPos2, cCount + na);
        o += cEnd - gEnd;
        for (int i = 0; i < n; i++)
        {
            if (have[i] >= 0) { W32(nd, cPos2 + 4 + 16 * have[i] + 8, (int)(maxIdx + 1 + i)); continue; }
            W32(nd, o, 1); W32(nd, o + 4, f.Glyphs[i].Unicode); W32(nd, o + 8, (int)(maxIdx + 1 + i));
            Buffer.BlockCopy(BitConverter.GetBytes(1.0f), 0, nd, o + 12, 4); o += 16;
        }
        int tail = o; Buffer.BlockCopy(d, cEnd, nd, o, d.Length - cEnd);
        int fixedH = 0;
        for (int p = tail; p + 8 <= nd.Length; p += 4)
            if (I32(nd, p) == W && I32(nd, p + 4) == H) { W32(nd, p + 4, newH); fixedH++; }
        if (fixedH == 0) throw new InvalidDataException("Не нашёл размер атласа в шрифте " + f.Name);
        app.Add(fi, nd);

        // материалы шрифта помнят высоту текстуры
        string prefix = f.Name.Split(' ')[0]; byte[] key = Encoding.ASCII.GetBytes("_TextureHeight");
        foreach (var kv in mats)
        {
            if (!kv.Key.StartsWith(prefix)) continue;
            foreach (int mi in kv.Value)
            {
                byte[] md = sa.Obj(mi); int at = IndexOf(md, key, 0);
                if (at < 4 || at + 20 > md.Length) continue;
                if (BitConverter.ToSingle(md, at + 16) == (float)H) app.Edits[sa.Abs(mi) + at + 16] = BitConverter.GetBytes((float)newH);
            }
        }
    }

    // ---------- проверка: в шрифте уже есть буква ё, значит файл уже русифицирован (нами или кем-то ещё)
    static bool IsPatched(string path)
    {
        using (var b = new Bundle(path))
        {
            var sa = new SFile(b, b.Find("sharedassets0.assets"));
            var monos = sa.Names(114, 4000, 28, delegate(string s) { return s == "NotoSans-SemiBold SDF"; });
            if (!monos.ContainsKey("NotoSans-SemiBold SDF")) throw new InvalidDataException("В игре нет шрифта NotoSans-SemiBold SDF. Похоже, игра обновилась.");
            byte[] d = sa.Obj(monos["NotoSans-SemiBold SDF"][0]);
            int gPos, gCount, cPos, cCount;
            if (!FindTables(d, out gPos, out gCount, out cPos, out cCount)) throw new InvalidDataException("Не разобрал шрифт");
            return CharIndex(d, cPos, cCount, 0x451) >= 0;
        }
    }

    static DoeResult Patch(string src, string dst, Dictionary<string, string> tr, Dictionary<string, int[]> grammar, List<DoeFont> fonts)
    {
        var res = new DoeResult();
        using (var b = new Bundle(src))
        {
            var edits = new SortedDictionary<long, byte[]>();
            Say("Шрифты: добавляю буквы Ё Ъ Э и правлю М"); Prog(30, 1000);
            var sa = new SFile(b, b.Find("sharedassets0.assets"));
            var app1 = new Appender(sa, edits);
            var names = new HashSet<string>(); foreach (var f in fonts) names.Add(f.Name);
            var monos = sa.Names(114, 4000, 28, delegate(string s) { return names.Contains(s); });
            var texs = sa.Names(28, 0, 0, delegate(string s) { return s.EndsWith(" Atlas"); });
            var mats = sa.Names(21, 0, 0, delegate(string s) { return s.EndsWith("Material"); });
            foreach (var f in fonts) PatchFont(b, sa, f, app1, monos, texs, mats);

            Say("Текст: вписываю перевод"); Prog(70, 1000);
            var rs = new SFile(b, b.Find("resources.assets"));
            var app2 = new Appender(rs, edits);
            var objs = rs.Names(114, 1500, 28, delegate(string s) { return s.StartsWith("language_") || s.EndsWith("NameData_uk"); });
            if (!objs.ContainsKey("language_en") || !objs.ContainsKey("language_uk")) throw new InvalidDataException("Не нашёл таблицы строк. Похоже, игра обновилась и установщик надо обновить.");
            var enK = new List<string>(); var enV = new List<string>(); int vp;
            ParseLang(rs.Obj(objs["language_en"][0]), enK, enV, out vp);
            var en = new Dictionary<string, string>(); for (int i = 0; i < enK.Count; i++) en[enK[i]] = enV[i];
            string langName; if (!tr.TryGetValue("language.ukrainian", out langName)) langName = "Русский";
            var seen = new HashSet<string>();
            foreach (var kv in objs)
            {
                if (!kv.Key.StartsWith("language_")) continue;
                int oi = kv.Value[0]; byte[] d = rs.Obj(oi);
                var K = new List<string>(); var V = new List<string>(); ParseLang(d, K, V, out vp);
                bool ru = kv.Key == "language_uk"; bool changed = false;
                for (int i = 0; i < K.Count; i++)
                {
                    string nv = V[i];
                    if (K[i] == "language.ukrainian") nv = langName;
                    else if (ru)
                    {
                        string t;
                        if (tr.TryGetValue(K[i], out t) && t.Length > 0) { nv = t; res.Translated++; seen.Add(K[i]); }
                        else { string e; nv = en.TryGetValue(K[i], out e) ? e : V[i]; if (nv.Length > 0) res.Fallback++; }
                    }
                    if (nv != V[i]) { V[i] = nv; changed = true; }
                }
                if (changed) app2.Add(oi, BuildLang(d, vp, V));
            }
            foreach (var k in tr.Keys) if (!seen.Contains(k) && k != "language.ukrainian") res.Unknown++;

            // таблицы рода и числа для генератора названий: у записи после ключа 24 служебных байта, потом род и число
            if (grammar != null && grammar.Count > 0)
            {
                var left = new HashSet<string>(grammar.Keys);
                foreach (var kv in objs)
                {
                    if (!kv.Key.EndsWith("NameData_uk")) continue;
                    foreach (int oi in kv.Value)
                    {
                        byte[] d = rs.Obj(oi);
                        foreach (var g in grammar)
                        {
                            byte[] kb = Encoding.UTF8.GetBytes(g.Key); byte[] pat = new byte[4 + kb.Length];
                            W32(pat, 0, kb.Length); Buffer.BlockCopy(kb, 0, pat, 4, kb.Length);
                            int at = -4;
                            while ((at = IndexOf(d, pat, at + 4)) >= 0)
                            {
                                int end = at + 4 + kb.Length;
                                if ((at & 3) != 0 || end >= d.Length || (A4(kb.Length) != kb.Length && d[end] != 0)) continue;
                                int gp = at + 4 + A4(kb.Length) + 24;
                                if (gp + 8 > d.Length) continue;
                                byte[] e = new byte[8]; W32(e, 0, g.Value[0]); W32(e, 4, g.Value[1]);
                                edits[rs.Abs(oi) + gp] = e; res.Grammar++; left.Remove(g.Key);
                            }
                        }
                    }
                }
                res.GrammarMissing = left.Count;
            }
            app1.Finish(); app2.Finish();
            Say("Собираю новый data.unity3d"); Prog(120, 1000);
            res.NewSize = Write(b, dst, new Appender[] { app1, app2 }, edits);
        }
        return res;
    }

    class Piece { public int Kind; public long Old; public long Len; public byte[] Bytes; public long NewStart; }

    // Новый архив: старые блоки переносятся как есть, заново пишутся только блоки с правками и вставками.
    // Вставки кратны размеру блока, поэтому всё, что лежит после них, остаётся на той же сетке блоков.
    static long Write(Bundle b, string dst, Appender[] apps, SortedDictionary<long, byte[]> edits)
    {
        Array.Sort(apps, delegate(Appender x, Appender y) { return x.S.N.Offset.CompareTo(y.S.N.Offset); });
        var pieces = new List<Piece>(); long cur = 0; long np = 0;
        var newNodes = new List<Node>();
        foreach (var n in b.Nodes) { var c = new Node(); c.Offset = n.Offset; c.Size = n.Size; c.Flags = n.Flags; c.Path = n.Path; newNodes.Add(c); }
        foreach (var a in apps)
        {
            byte[] x = a.Data.ToArray(); if (x.Length == 0) continue;
            long end = a.S.N.Offset + a.S.N.Size; long k = (x.Length + BS - 1) / BS;
            var p1 = new Piece(); p1.Kind = 0; p1.Old = cur; p1.Len = end - cur; p1.NewStart = np; pieces.Add(p1); np += p1.Len;
            var p2 = new Piece(); p2.Kind = 1; p2.Bytes = x; p2.Len = x.Length; p2.NewStart = np; pieces.Add(p2); np += p2.Len;
            var p3 = new Piece(); p3.Kind = 2; p3.Len = k * BS - x.Length; p3.NewStart = np; pieces.Add(p3); np += p3.Len;
            for (int i = 0; i < b.Nodes.Count; i++)
            {
                if (b.Nodes[i] == a.S.N) newNodes[i].Size += x.Length;
                else if (b.Nodes[i].Offset >= end) newNodes[i].Offset += k * BS;
            }
            cur = end;
        }
        var pl = new Piece(); pl.Kind = 0; pl.Old = cur; pl.Len = b.TotalU - cur; pl.NewStart = np; pieces.Add(pl); np += pl.Len;
        long total = np;

        var dirty = new HashSet<int>();
        foreach (var e in edits) for (long o = e.Key / BS; o <= (e.Key + e.Value.Length - 1) / BS; o++) dirty.Add((int)o);

        int nb = (int)((total + BS - 1) / BS);
        int[] srcIdx = new int[nb]; uint[] us = new uint[nb]; uint[] cs = new uint[nb]; ushort[] fl = new ushort[nb];
        int pi = 0;
        for (int i = 0; i < nb; i++)
        {
            long s = (long)i * BS; int len = (int)Math.Min(BS, total - s);
            while (pieces[pi].NewStart + pieces[pi].Len <= s) pi++;
            Piece p = pieces[pi]; srcIdx[i] = -1; us[i] = (uint)len;
            if (p.Kind == 0 && s + len <= p.NewStart + p.Len)
            {
                long oo = p.Old + (s - p.NewStart);
                if (oo % BS == 0)
                {
                    int oi = (int)(oo / BS);
                    if (oi < b.NB && b.BUS[oi] == len && !dirty.Contains(oi)) { srcIdx[i] = oi; cs[i] = b.BCS[oi]; fl[i] = b.BF[oi]; }
                }
            }
            if (srcIdx[i] < 0) { cs[i] = (uint)len; fl[i] = 0; }
        }

        var bi = new MemoryStream();
        bi.Write(b.Hash, 0, 16); WB32(bi, (uint)nb);
        for (int i = 0; i < nb; i++) { WB32(bi, us[i]); WB32(bi, cs[i]); bi.WriteByte((byte)(fl[i] >> 8)); bi.WriteByte((byte)fl[i]); }
        WB32(bi, (uint)newNodes.Count);
        foreach (var n in newNodes) { WB64(bi, n.Offset); WB64(bi, n.Size); WB32(bi, n.Flags); byte[] pb = Encoding.UTF8.GetBytes(n.Path); bi.Write(pb, 0, pb.Length); bi.WriteByte(0); }
        byte[] biRaw = bi.ToArray(); byte[] biC = Lz4Compress(biRaw);
        byte[] biChk = new byte[biRaw.Length]; Lz4(biC, 0, biC.Length, biChk, biChk.Length);
        for (int i = 0; i < biRaw.Length; i++) if (biChk[i] != biRaw[i]) throw new InvalidDataException("Таблица блоков сжалась с ошибкой");
        if (biC.Length >= biRaw.Length) throw new InvalidDataException("Таблица блоков не сжалась");

        var hd = new MemoryStream();
        byte[] sig = Encoding.ASCII.GetBytes("UnityFS"); hd.Write(sig, 0, 7); hd.WriteByte(0);
        WB32(hd, b.Version);
        byte[] v5 = Encoding.ASCII.GetBytes(b.Ver5); hd.Write(v5, 0, v5.Length); hd.WriteByte(0);
        byte[] rv = Encoding.ASCII.GetBytes(b.Rev); hd.Write(rv, 0, rv.Length); hd.WriteByte(0);
        long sizePos = hd.Length;
        WB64(hd, 0); WB32(hd, (uint)biC.Length); WB32(hd, (uint)biRaw.Length); WB32(hd, b.Flags);
        while ((hd.Length & 15) != 0) hd.WriteByte(0);
        hd.Write(biC, 0, biC.Length);
        if ((b.Flags & 0x200) != 0) while ((hd.Length & 15) != 0) hd.WriteByte(0);
        long fileSize = hd.Length; for (int i = 0; i < nb; i++) fileSize += cs[i];
        byte[] hb = hd.ToArray(); WBE64(hb, (int)sizePos, fileSize);

        using (var o = new FileStream(dst, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 20))
        using (var rd = new FileStream(b.F.Name, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20))
        {
            o.Write(hb, 0, hb.Length);
            byte[] buf = new byte[8 << 20]; int lastPct = -1; int k = 0;
            while (k < nb)
            {
                if (srcIdx[k] >= 0)
                {
                    int j = k; while (j + 1 < nb && srcIdx[j + 1] == srcIdx[j] + 1) j++;
                    long from = b.BC[srcIdx[k]]; long to = b.BC[srcIdx[j]] + b.BCS[srcIdx[j]];
                    rd.Position = from; long left = to - from;
                    while (left > 0)
                    {
                        int r = rd.Read(buf, 0, (int)Math.Min(buf.Length, left)); if (r <= 0) throw new EndOfStreamException();
                        o.Write(buf, 0, r); left -= r;
                        int pct = (int)(o.Position * 100 / fileSize); if (pct != lastPct) { lastPct = pct; Prog(120 + pct * 86 / 10, 1000); }
                    }
                    k = j + 1;
                }
                else
                {
                    long s = (long)k * BS; int len = (int)us[k]; byte[] m = new byte[len];
                    foreach (var p in pieces)
                    {
                        long a0 = Math.Max(s, p.NewStart), a1 = Math.Min(s + len, p.NewStart + p.Len);
                        if (a0 >= a1) continue;
                        int dp = (int)(a0 - s), n = (int)(a1 - a0);
                        if (p.Kind == 1) Buffer.BlockCopy(p.Bytes, (int)(a0 - p.NewStart), m, dp, n);
                        else if (p.Kind == 0)
                        {
                            long oo = p.Old + (a0 - p.NewStart); b.Read(oo, m, dp, n);
                            foreach (var e in edits)
                            {
                                long e0 = Math.Max(oo, e.Key), e1 = Math.Min(oo + n, e.Key + e.Value.Length);
                                if (e0 < e1) Buffer.BlockCopy(e.Value, (int)(e0 - e.Key), m, dp + (int)(e0 - oo), (int)(e1 - e0));
                            }
                        }
                    }
                    o.Write(m, 0, len); k++;
                }
            }
            if (o.Position != fileSize) throw new InvalidDataException("Размер собранного файла не сошёлся");
        }
        return fileSize;
    }

    // ---------- проверка собранного файла: открыть его заново и прочитать то, что вписали
    static string Verify(string path)
    {
        using (var b = new Bundle(path))
        {
            var rs = new SFile(b, b.Find("resources.assets"));
            var objs = rs.Names(114, 1500, 28, delegate(string s) { return s == "language_uk"; });
            var K = new List<string>(); var V = new List<string>(); int vp;
            ParseLang(rs.Obj(objs["language_uk"][0]), K, V, out vp);
            string name = ""; for (int i = 0; i < K.Count; i++) if (K[i] == "language.ukrainian") name = V[i];
            var sa = new SFile(b, b.Find("sharedassets0.assets"));
            var monos = sa.Names(114, 4000, 28, delegate(string s) { return s == "NotoSans-SemiBold SDF"; });
            byte[] d = sa.Obj(monos["NotoSans-SemiBold SDF"][0]);
            int gPos, gCount, cPos, cCount; FindTables(d, out gPos, out gCount, out cPos, out cCount);
            if (CharIndex(d, cPos, cCount, 0x451) < 0) throw new InvalidDataException("В собранном файле нет новых букв");
            return K.Count + " строк, язык: " + name;
        }
    }

    // ---------- перевод, таблицы рода и буквы из папок рядом с установщиком
    static string Unescape(string s)
    {
        var sb = new StringBuilder(s.Length);
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            if (c == '\\' && i + 1 < s.Length)
            {
                char n = s[++i];
                if (n == 'n') sb.Append('\n'); else if (n == 't') sb.Append('\t'); else if (n == '\\') sb.Append('\\'); else sb.Append('\\').Append(n);
            }
            else sb.Append(c);
        }
        return sb.ToString();
    }
    public static Dictionary<string, string> LoadTranslation(string dir, out string version)
    {
        version = ""; var tr = new Dictionary<string, string>();
        if (!Directory.Exists(dir)) throw new InvalidDataException("Рядом с установщиком нет папки translation. Распакуй архив целиком и запусти установщик из распакованной папки.");
        foreach (string f in Directory.GetFiles(dir, "*.txt", SearchOption.AllDirectories))
            foreach (string line in File.ReadAllLines(f, Encoding.UTF8))
            {
                if (line.Length == 0 || line[0] == '#') continue;
                int t = line.IndexOf('\t'); if (t <= 0) continue;
                if (line[0] == '@') { if (line.Substring(0, t) == "@version") version = line.Substring(t + 1).Trim(); continue; }
                if (t + 1 < line.Length) tr[line.Substring(0, t)] = Unescape(line.Substring(t + 1));   // пустой перевод: строка остаётся как в оригинале
            }
        return tr;
    }
    static Dictionary<string, int[]> LoadGrammar(string dir)
    {
        var g = new Dictionary<string, int[]>();
        if (!Directory.Exists(dir)) return g;
        foreach (string f in Directory.GetFiles(dir, "*.txt", SearchOption.AllDirectories))
            foreach (string line in File.ReadAllLines(f, Encoding.UTF8))
            {
                if (line.Length == 0 || line[0] == '#') continue;
                string[] p = line.Split('\t'); if (p.Length < 3) continue;
                g[p[0]] = new int[] { int.Parse(p[1]), int.Parse(p[2]) };
            }
        return g;
    }
    static float F(object o) { return Convert.ToSingle(o, System.Globalization.CultureInfo.InvariantCulture); }
    static List<DoeFont> LoadFonts(string dir)
    {
        var list = new List<DoeFont>();
        if (!Directory.Exists(dir)) throw new InvalidDataException("Рядом с установщиком нет папки fonts. Распакуй архив целиком и запусти установщик из распакованной папки.");
        var js = new JavaScriptSerializer(); js.MaxJsonLength = 64 << 20;
        foreach (string f in Directory.GetFiles(dir, "*.json"))
        {
            var j = js.Deserialize<Dictionary<string, object>>(File.ReadAllText(f, Encoding.UTF8));
            var df = new DoeFont(); df.Name = (string)j["font"]; df.CellPad = Convert.ToInt32(j["cellpad"]);
            foreach (object go in (System.Collections.IEnumerable)j["glyphs"])
            {
                var g = (Dictionary<string, object>)go; var dg = new DoeGlyph();
                dg.Unicode = Convert.ToInt32(g["unicode"]); dg.CellW = Convert.ToInt32(g["cw"]); dg.CellH = Convert.ToInt32(g["ch_h"]);
                dg.W = F(g["w"]); dg.H = F(g["h"]); dg.BX = F(g["bx"]); dg.BY = F(g["by"]); dg.Adv = F(g["adv"]);
                dg.Data = Convert.FromBase64String((string)g["data"]);
                df.Glyphs.Add(dg);
            }
            list.Add(df);
        }
        return list;
    }

    const string SteamHint = "Верни оригинал через Steam: Библиотека → Dungeons of Eternity → ПКМ → Свойства → Установленные файлы → Проверить целостность. Потом запусти установщик снова.";

    // Файлы другого русификатора, у которых рядом лежит оригинал с .bak: возвращаем оригиналы,
    // потому что его файлы рассчитаны на его же data.unity3d
    static void RestoreForeign(string dir)
    {
        foreach (string f in Directory.GetFiles(dir, "*.bak"))
        {
            string name = Path.GetFileName(f);
            if (String.Equals(name, "data.unity3d.bak", StringComparison.OrdinalIgnoreCase)) continue;
            string orig = f.Substring(0, f.Length - 4);
            if (File.Exists(orig)) File.Delete(orig);
            File.Move(f, orig);
            Say("Вернул оригинал файла " + Path.GetFileName(orig));
        }
    }

    // ---------- вся установка (или откат) от начала до конца. Возвращает 0, если всё получилось.
    public static int Run(string root, string here, bool restore, bool keepBackup)
    {
        string dir = Path.Combine(root, "DoE_Data");
        string data = Path.Combine(dir, "data.unity3d"), bak = data + ".bak", tmp = data + ".new", marker = Path.Combine(dir, "ru_patch.txt");
        if (!File.Exists(data)) { Say("В этой папке нет файла DoE_Data\\data.unity3d."); return 1; }
        if (Process.GetProcessesByName("DoE").Length > 0) { Say("Игра запущена. Закрой её и нажми кнопку ещё раз."); return 1; }
        if (restore)
        {
            if (!File.Exists(bak)) { Say("Копии оригинала нет. " + SteamHint); return 1; }
            Say("Возвращаю оригинальный файл игры");
            File.Delete(data); File.Move(bak, data);
            if (File.Exists(marker)) File.Delete(marker);
            Prog(1000, 1000);
            Say("Оригинал возвращён, русификатор снят.");
            return 0;
        }
        string version; var tr = LoadTranslation(Path.Combine(here, "translation"), out version);
        var grammar = LoadGrammar(Path.Combine(here, "grammar"));
        var fonts = LoadFonts(Path.Combine(here, "fonts"));
        if (tr.Count == 0 || fonts.Count == 0) { Say("В папках translation или fonts пусто. Распакуй архив целиком."); return 1; }
        Say("Строк перевода: " + tr.Count);
        Say("Проверяю файл игры");
        Prog(10, 1000);
        // Из чего собираем. Оригинал: текущий файл, если он не тронут, иначе копия рядом.
        // Если оригинала нет совсем, перевод вписывается поверх уже русифицированного файла.
        bool patched = IsPatched(data); bool ours = File.Exists(marker);
        bool bakIsOriginal = File.Exists(bak) && !IsPatched(bak);
        string src = data; bool srcIsOriginal = !patched;
        if (patched && bakIsOriginal)
        {
            src = bak; srcIsOriginal = true;
            Say(ours ? "Русификатор уже стоит, собираю заново из копии оригинала." : "Стоит другой русификатор. Заменяю его: собираю из копии оригинала.");
        }
        else if (patched) Say("Русификатор уже стоит, копии оригинала нет: обновляю только текст, шрифты остаются от прошлой установки.");
        long need = new FileInfo(src).Length + (64L << 20);
        var drive = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(data)));
        if (drive.AvailableFreeSpace < need) { Say(String.Format("На диске {0} мало места: на время установки нужно {1:0.0} ГБ свободных.", drive.Name, need / 1073741824.0)); return 1; }
        if (File.Exists(tmp)) File.Delete(tmp);
        try
        {
            DoeResult r = Patch(src, tmp, tr, grammar, fonts);
            Say("Проверяю собранный файл");
            Prog(985, 1000);
            string check = Verify(tmp);
            bool hasBackup = false;
            if (src == data)
            {
                if (File.Exists(bak)) File.Delete(bak);          // старая копия от прошлой версии игры
                if (srcIsOriginal && keepBackup) { File.Move(data, bak); hasBackup = true; }
                else File.Delete(data);
            }
            else
            {
                File.Delete(data);
                if (keepBackup) hasBackup = true; else File.Delete(bak);
            }
            File.Move(tmp, data);
            if (patched && !ours && srcIsOriginal) RestoreForeign(dir);
            File.WriteAllText(marker, "Dungeons of Eternity RU " + version, Encoding.UTF8);
            Prog(1000, 1000);
            Say("Переведено строк: " + r.Translated + ", пока на английском: " + r.Fallback + ". Проверка: " + check + ".");
            if (r.Unknown > 0) Say("В переводе есть " + r.Unknown + " ключей, которых нет в этой версии игры. Они пропущены.");
            if (r.Grammar > 0) Say("Таблицы рода для названий: записей поправлено " + r.Grammar + ".");
            if (r.GrammarMissing > 0) Say("В таблицах рода не нашлось " + r.GrammarMissing + " ключей.");
            if (hasBackup) Say("Копия оригинала лежит рядом как data.unity3d.bak, кнопка «Вернуть оригинал» ставит её на место.");
            else if (keepBackup) Say("Копию оригинала сделать не из чего: файл игры уже был изменён. Вернуть оригинал можно через проверку целостности файлов в Steam.");
            else Say("Копии оригинала нет. Вернуть оригинал можно через проверку целостности файлов в Steam (игра скачается заново).");
            Say("Готово. Запусти игру и выбери Settings → Language → Русский.");
            return 0;
        }
        catch
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            throw;
        }
    }
}

// ===== Окно установщика =====
public class Window : Form
{
    // Единственный вызов системной функции: сказать Windows, что окно само учитывает
    // масштаб экрана. Без этого на мониторах с масштабом 125–200% текст в окне мыльный.
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

    const string Rel = "DoE_Data\\data.unity3d";
    readonly string here;
    readonly TextBox pathBox = new TextBox();
    readonly Button browse = new Button();
    readonly Button install = new Button();
    readonly Button restore = new Button();
    readonly CheckBox backup = new CheckBox();
    readonly Label backupNote = new Label();
    string lastRoot = "";
    readonly Label status = new Label();
    readonly ProgressBar bar = new ProgressBar();
    readonly TextBox log = new TextBox();
    bool running, finished;
    string lastLine = "";

    public static void Open(string gameDir, string here)
    {
        try { SetProcessDPIAware(); } catch { }
        Application.EnableVisualStyles();
        Application.Run(new Window(gameDir, here));
    }

    // Проверка без показа окна: собрать окно, прочитать перевод, вернуть строку состояния
    public static string SelfTest(string gameDir, string here)
    {
        using (var w = new Window(gameDir, here)) return w.Text + " | " + w.status.Text.Replace("\n", " / ") + " | install=" + w.install.Enabled + " restore=" + w.restore.Enabled + " backup=" + w.backup.Enabled + "/" + w.backup.Checked + " size=" + w.ClientSize.Width + "x" + w.ClientSize.Height;
    }

    Window(string gameDir, string here)
    {
        this.here = here;
        string version; Patcher.LoadTranslation(Path.Combine(here, "translation"), out version);
        Text = "Русификатор Dungeons of Eternity " + version;
        Font = new Font("Segoe UI", 9F);
        AutoScaleDimensions = new SizeF(96F, 96F);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(560, 400);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;

        Label caption = new Label();
        caption.Text = "Папка игры:";
        caption.SetBounds(16, 14, 528, 20);
        pathBox.SetBounds(16, 38, 432, 25);
        pathBox.Text = gameDir;
        browse.Text = "Обзор…";
        browse.SetBounds(456, 37, 88, 27);
        status.SetBounds(16, 74, 528, 50);
        backup.Text = "Создать копию для отката (займёт около 8 ГБ на диске)";
        backup.SetBounds(16, 128, 528, 22);
        backupNote.Text = "Без копии вернуть оригинал можно только через Steam: проверка целостности файлов скачает игру заново, около 8 ГБ.";
        backupNote.ForeColor = SystemColors.GrayText;
        backupNote.SetBounds(34, 151, 510, 34);
        bar.SetBounds(16, 192, 528, 18);
        bar.Maximum = 1000;
        log.Multiline = true;
        log.ReadOnly = true;
        log.ScrollBars = ScrollBars.Vertical;
        log.SetBounds(16, 220, 528, 124);
        restore.Text = "Вернуть оригинал";
        restore.SetBounds(16, 356, 150, 30);
        install.Text = "Установить";
        install.SetBounds(404, 356, 140, 30);
        Controls.AddRange(new Control[] { caption, pathBox, browse, status, backup, backupNote, bar, log, restore, install });
        AcceptButton = install;

        pathBox.TextChanged += (s, e) => Check();
        browse.Click += (s, e) => Browse();
        install.Click += (s, e) => { if (finished) Close(); else Start(false); };
        restore.Click += (s, e) => Start(true);
        FormClosing += (s, e) => { if (running) e.Cancel = true; };
        Shown += (s, e) => { if (install.Enabled) install.Focus(); };
        Check();
    }

    // Найти папку игры: указанная папка или одна из папок выше неё
    static string FindRoot(string dir)
    {
        try
        {
            DirectoryInfo d = new DirectoryInfo(dir.Trim().Trim('"'));
            while (d != null)
            {
                if (File.Exists(Path.Combine(d.FullName, Rel))) return d.FullName;
                d = d.Parent;
            }
        }
        catch { }
        return null;
    }

    void SetStatus(string text, Color color) { status.Text = text; status.ForeColor = color; }

    // Проверить путь в поле и включить или выключить кнопки
    void Check()
    {
        if (running || finished) return;
        string root = FindRoot(pathBox.Text);
        bool hasBak = root != null && File.Exists(Path.Combine(root, Rel + ".bak"));
        bool hasMark = root != null && File.Exists(Path.Combine(root, "DoE_Data\\ru_patch.txt"));
        install.Enabled = root != null;
        restore.Enabled = hasBak;
        // Копию можно сделать, только пока есть оригинал: нетронутый файл игры или копия рядом
        backup.Enabled = root != null && (hasBak || !hasMark);
        if ((root ?? "") != lastRoot) { lastRoot = root ?? ""; backup.Checked = hasBak; }
        if (!backup.Enabled) backup.Checked = false;
        if (root != null && File.Exists(Path.Combine(root, "DoE_Data\\ru_patch.txt")))
            SetStatus("Русификатор уже стоит. «Установить» соберёт его заново, например после обновления перевода.\nЗакрой игру, если она запущена.", SystemColors.ControlText);
        else if (root != null)
            SetStatus("Игра найдена. Закрой её, если она запущена, и нажми «Установить».\nНа время установки нужно около 9 ГБ свободного места.", SystemColors.ControlText);
        else if (pathBox.Text.Trim().Length == 0)
            SetStatus("Не нашёл игру в Steam. Нажми «Обзор…» и выбери папку Dungeons of Eternity.\nГде она: Steam → Библиотека → Dungeons of Eternity → ПКМ → Управление → Просмотреть локальные файлы.", SystemColors.ControlText);
        else
            SetStatus("В этой папке нет игры. Выбери папку Dungeons of Eternity.", Color.Firebrick);
    }

    void Browse()
    {
        using (FolderBrowserDialog dlg = new FolderBrowserDialog())
        {
            dlg.Description = "Выбери папку игры Dungeons of Eternity";
            dlg.ShowNewFolderButton = false;
            string root = FindRoot(pathBox.Text);
            if (root != null) dlg.SelectedPath = root;
            if (dlg.ShowDialog(this) != DialogResult.OK) return;
            root = FindRoot(dlg.SelectedPath);
            pathBox.Text = root != null ? root : dlg.SelectedPath;
        }
    }

    void AddLine(string s)
    {
        Console.WriteLine(s);
        if (s.Trim().Length > 0) lastLine = s.Trim();
        log.AppendText(s + Environment.NewLine);
    }

    void Start(bool restoreMode)
    {
        string root = FindRoot(pathBox.Text);
        if (root == null) return;
        pathBox.Text = root;
        running = true;
        install.Enabled = false;
        restore.Enabled = false;
        backup.Enabled = false;
        browse.Enabled = false;
        pathBox.ReadOnly = true;
        log.Clear();
        bar.Value = 0;
        SetStatus(restoreMode ? "Возвращаю оригинал…" : "Устанавливаю… Это занимает от нескольких секунд до пары минут.", SystemColors.ControlText);
        Patcher.Log = s => BeginInvoke((Action)(() => AddLine(s)));
        Patcher.Progress = (value, max) => BeginInvoke((Action)(() => { bar.Maximum = max; bar.Value = Math.Max(0, Math.Min(value, max)); }));
        bool keep = backup.Checked;
        Thread worker = new Thread(() =>
        {
            int code;
            try { code = Patcher.Run(root, here, restoreMode, keep); }
            catch (Exception ex) { Patcher.Log("Ошибка: " + ex.Message); code = 1; }
            BeginInvoke((Action)(() => Finish(code)));
        });
        worker.IsBackground = true;
        worker.Start();
    }

    void Finish(int code)
    {
        running = false;
        if (code == 0)
        {
            finished = true;
            bar.Value = bar.Maximum;
            SetStatus(lastLine, Color.ForestGreen);
            install.Text = "Закрыть";
            install.Enabled = true;
            install.Focus();
        }
        else
        {
            SetStatus(lastLine, Color.Firebrick);
            browse.Enabled = true;
            pathBox.ReadOnly = false;
            lastRoot = "?";
            Check();
        }
    }
}
// ===== Конец окна установщика =====
}
'@

# 3. Запуск: собрать код из раздела 2 и открыть окно установщика
try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Add-Type -TypeDefinition $source -Language CSharp -ReferencedAssemblies System.Windows.Forms, System.Drawing, System.Core, System.Web.Extensions -IgnoreWarnings
    if ($NoWindow) {
        [DoeRu.Patcher]::Log = [Action[string]] { param($m) Write-Host $m }
        exit ([DoeRu.Patcher]::Run($GameDir, $here, [bool]$Restore, [bool]$Backup))
    }
    if ($SelfTest) { Write-Host ([DoeRu.Window]::SelfTest($GameDir, $here)); exit 0 }
    Write-Host "Открываю окно установщика. Это окно закроется само, когда закроешь установщик."
    [DoeRu.Window]::Open($GameDir, $here)
} catch {
    $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
    $msg = "Ошибка: " + $e.Message
    Write-Host $msg
    if (-not $NoWindow -and -not $SelfTest) { try { [System.Windows.Forms.MessageBox]::Show($msg, "Русификатор Dungeons of Eternity") | Out-Null } catch {} }
    exit 1
}
