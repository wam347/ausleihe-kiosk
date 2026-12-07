# ACR122U-Bridge fuer den Ausleihe-Kiosk (Windows, ohne Installation)
# Liest NFC-Chips (NTAG) ueber den Windows-PC/SC-Dienst und meldet den Code
# (z. B. RPI-001 aus ...?scan=RPI-001) an den Kiosk-Server.
param(
    [string]$Kiosk  = "http://192.168.2.40:3050",
    [string]$Key    = "",
    [string]$Reader = "ACR",
    [bool]$UidFallback = $true   # Karten ohne NDEF-Link (z. B. Mifare Classic) ueber ihre UID anmelden
)

$cs = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class TagResult
{
    public int State;      // 0 = kein Chip, 1 = gelesen, 2 = Fehler
    public string Uid = "";
    public string Text = "";
    public string Error = "";
}

public static class Acr
{
    [DllImport("winscard.dll")]
    static extern int SCardEstablishContext(int scope, IntPtr r1, IntPtr r2, out IntPtr ctx);

    [DllImport("winscard.dll", EntryPoint = "SCardListReadersW", CharSet = CharSet.Unicode)]
    static extern int SCardListReaders(IntPtr ctx, string groups, [Out] char[] readers, ref int len);

    [DllImport("winscard.dll", EntryPoint = "SCardConnectW", CharSet = CharSet.Unicode)]
    static extern int SCardConnect(IntPtr ctx, string reader, int share, int protocols, out IntPtr card, out int active);

    [DllImport("winscard.dll")]
    static extern int SCardDisconnect(IntPtr card, int disposition);

    [DllImport("winscard.dll")]
    static extern int SCardTransmit(IntPtr card, IntPtr sendPci, byte[] send, int sendLen, IntPtr recvPci, byte[] recv, ref int recvLen);

    static IntPtr ctx = IntPtr.Zero;

    public static string FindReader(string filter)
    {
        int rc;
        if (ctx == IntPtr.Zero)
        {
            rc = SCardEstablishContext(0, IntPtr.Zero, IntPtr.Zero, out ctx);
            if (rc != 0) { ctx = IntPtr.Zero; return null; }
        }
        int len = 0;
        rc = SCardListReaders(ctx, null, null, ref len);
        if (rc != 0 || len < 2) return null;
        char[] buf = new char[len];
        rc = SCardListReaders(ctx, null, buf, ref len);
        if (rc != 0) return null;
        string first = null;
        foreach (string name in new string(buf).Split('\0'))
        {
            if (name.Length == 0) continue;
            if (first == null) first = name;
            if (filter != null && filter.Length > 0 &&
                name.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0) return name;
        }
        return first;
    }

    static byte[] Tx(IntPtr card, IntPtr pci, byte[] cmd)
    {
        byte[] recv = new byte[300];
        int rl = recv.Length;
        int rc = SCardTransmit(card, pci, cmd, cmd.Length, IntPtr.Zero, recv, ref rl);
        if (rc != 0 || rl < 2) return null;
        byte[] r = new byte[rl];
        Array.Copy(recv, r, rl);
        return r;
    }

    static bool Ok(byte[] r)
    {
        return r != null && r.Length >= 2 && r[r.Length - 2] == 0x90 && r[r.Length - 1] == 0x00;
    }

    // true, solange ein Chip auf dem Leser liegt
    public static bool Present(string reader)
    {
        IntPtr card; int active;
        int rc = SCardConnect(ctx, reader, 2, 3, out card, out active);
        if (rc != 0) return false;
        SCardDisconnect(card, 0);
        return true;
    }

    public static TagResult Read(string reader)
    {
        TagResult res = new TagResult();
        IntPtr card; int active;
        int rc = SCardConnect(ctx, reader, 2, 3, out card, out active);
        if (rc != 0) return res;   // kein Chip aufgelegt

        IntPtr pci = Marshal.AllocHGlobal(8);
        try
        {
            Marshal.WriteInt32(pci, 0, active);
            Marshal.WriteInt32(pci, 4, 8);

            byte[] uid = Tx(card, pci, new byte[] { 0xFF, 0xCA, 0x00, 0x00, 0x00 });
            if (Ok(uid)) res.Uid = BitConverter.ToString(uid, 0, uid.Length - 2).Replace("-", "");

            // NTAG: Nutzdaten ab Seite 4, je Lesebefehl 16 Byte
            List<byte> data = new List<byte>();
            int page = 4;
            int need = 16;
            int tlvStart = -1, tlvLen = -1;
            while (data.Count < need)
            {
                if (page > 130) { res.State = 2; res.Error = "Chip zu gross / kein NDEF"; return res; }
                byte[] r = Tx(card, pci, new byte[] { 0xFF, 0xB0, 0x00, (byte)page, 0x10 });
                if (!Ok(r))
                {
                    res.State = 2;
                    res.Error = "Chip nicht lesbar (kein NTAG?)";
                    return res;
                }
                for (int i = 0; i < 16; i++) data.Add(r[i]);
                page += 4;

                if (tlvStart < 0)
                {
                    // TLV-Block suchen: 0x03 = NDEF-Nachricht
                    int p = 0;
                    while (p < data.Count)
                    {
                        byte t = data[p];
                        if (t == 0x00) { p++; continue; }
                        if (t == 0xFE) { res.State = 2; res.Error = "Chip ist leer"; return res; }
                        if (p + 1 >= data.Count) break;
                        int l = data[p + 1];
                        int hdr = 2;
                        if (l == 0xFF)
                        {
                            if (p + 3 >= data.Count) break;
                            l = (data[p + 2] << 8) | data[p + 3];
                            hdr = 4;
                        }
                        if (t == 0x03) { tlvStart = p + hdr; tlvLen = l; need = tlvStart + tlvLen; break; }
                        p += hdr + l;
                        need = Math.Max(need, p + 4);
                    }
                    if (tlvStart < 0) need = Math.Max(need, data.Count + 16);
                    if (tlvStart < 0 && data.Count >= 64) { res.State = 2; res.Error = "Keine NDEF-Daten"; return res; }
                }
            }
            if (tlvStart < 0 || tlvLen <= 0) { res.State = 2; res.Error = "Keine NDEF-Daten"; return res; }

            byte[] msg = new byte[tlvLen];
            data.CopyTo(tlvStart, msg, 0, tlvLen);
            res.Text = ParseNdef(msg);
            res.State = 1;
            return res;
        }
        finally
        {
            Marshal.FreeHGlobal(pci);
            SCardDisconnect(card, 0);
        }
    }

    static readonly string[] Prefix = new string[] {
        "", "http://www.", "https://www.", "http://", "https://", "tel:", "mailto:"
    };

    // Liefert alle Text-/URI-Datensaetze, je einer pro Zeile
    public static string ParseNdef(byte[] m)
    {
        StringBuilder sb = new StringBuilder();
        int i = 0;
        while (i < m.Length)
        {
            byte h = m[i++];
            bool sr = (h & 0x10) != 0;
            bool il = (h & 0x08) != 0;
            int tnf = h & 0x07;
            if (i >= m.Length) break;
            int typeLen = m[i++];
            int payLen;
            if (sr) { if (i >= m.Length) break; payLen = m[i++]; }
            else
            {
                if (i + 4 > m.Length) break;
                payLen = (m[i] << 24) | (m[i + 1] << 16) | (m[i + 2] << 8) | m[i + 3];
                i += 4;
            }
            int idLen = 0;
            if (il) { if (i >= m.Length) break; idLen = m[i++]; }
            if (i + typeLen + idLen + payLen > m.Length) break;
            string type = Encoding.ASCII.GetString(m, i, typeLen);
            i += typeLen + idLen;
            if (tnf == 1 && type == "U" && payLen >= 1)
            {
                int code = m[i];
                string pre = code < Prefix.Length ? Prefix[code] : "";
                sb.AppendLine(pre + Encoding.UTF8.GetString(m, i + 1, payLen - 1));
            }
            else if (tnf == 1 && type == "T" && payLen >= 1)
            {
                int lang = m[i] & 0x3F;
                bool utf16 = (m[i] & 0x80) != 0;
                int start = i + 1 + lang;
                int cnt = payLen - 1 - lang;
                if (cnt > 0)
                    sb.AppendLine((utf16 ? Encoding.BigEndianUnicode : Encoding.UTF8).GetString(m, start, cnt));
            }
            i += payLen;
            if ((h & 0x40) != 0) break;   // ME: letzter Datensatz
        }
        return sb.ToString();
    }
}
'@

Add-Type -TypeDefinition $cs

function Get-CodeFromText([string]$text) {
    foreach ($line in ($text -split "`r?`n")) {
        $l = $line.Trim()
        if (-not $l) { continue }
        if ($l -match '[?&]scan=([^&#\s]+)') { return [uri]::UnescapeDataString($Matches[1]) }
    }
    foreach ($line in ($text -split "`r?`n")) {
        $l = $line.Trim()
        if ($l -match '^[A-Za-z0-9._-]{1,60}$') { return $l }
    }
    return $null
}

function Send-Code([string]$code) {
    $json = ConvertTo-Json @{ code = $code } -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $headers = @{}
    if ($Key) { $headers['x-reader-key'] = $Key }
    return Invoke-RestMethod -Uri ($Kiosk.TrimEnd('/') + '/api/tag') -Method Post `
        -Body $bytes -ContentType 'application/json; charset=utf-8' -Headers $headers -TimeoutSec 5
}

function Deliver([string]$code) {
    try {
        $resp = Send-Code $code
        if ($resp.kiosks -lt 1) {
            Write-Host "$code gelesen, aber keine Kiosk-Seite ist geoeffnet." -ForegroundColor Yellow
            Beep 500 250
        } else {
            Write-Host "$code gesendet." -ForegroundColor Green
            Beep 1200 120
        }
    } catch {
        Write-Host ("Kiosk nicht erreichbar ({0}): {1}" -f $Kiosk, $_.Exception.Message) -ForegroundColor Red
        Beep 300 400
    }
}

function Beep([int]$freq, [int]$ms) { try { [Console]::Beep($freq, $ms) } catch { } }

Write-Host "ACR122U-Bridge -> $Kiosk"
Write-Host "Chip auf den Leser legen. Beenden mit Strg+C." -ForegroundColor Cyan

$present = $false
$fails = 0
$warnedNoReader = $false
$readerName = $null

while ($true) {
    if (-not $readerName) {
        $readerName = [Acr]::FindReader($Reader)
        if (-not $readerName) {
            if (-not $warnedNoReader) {
                Write-Host "Kein Kartenleser gefunden. USB-Stecker pruefen, NFC Tools schliessen." -ForegroundColor Yellow
                $warnedNoReader = $true
            }
            Start-Sleep -Seconds 2
            continue
        }
        $warnedNoReader = $false
        Write-Host "Leser: $readerName" -ForegroundColor Green
    }

    if ($present) {
        if (-not [Acr]::Present($readerName)) { $present = $false; $fails = 0 }
        Start-Sleep -Milliseconds 250
        continue
    }

    $r = [Acr]::Read($readerName)
    if ($r.State -eq 0) { Start-Sleep -Milliseconds 250; continue }

    if ($r.State -eq 1) {
        $present = $true
        $code = Get-CodeFromText $r.Text
        if (-not $code) {
            Write-Host ("Chip {0}: kein Code erkannt. Inhalt: {1}" -f $r.Uid, $r.Text.Trim()) -ForegroundColor Yellow
            Beep 400 300
            continue
        }
        Deliver $code
    } else {
        $fails++
        if ($fails -ge 3) {
            $present = $true
            if ($UidFallback -and $r.Uid) {
                Write-Host ("Chip {0}: {1} - nutze die Chip-Nummer." -f $r.Uid, $r.Error) -ForegroundColor DarkYellow
                Deliver $r.Uid
            } else {
                Write-Host ("Chip {0}: {1}" -f $r.Uid, $r.Error) -ForegroundColor Yellow
                Beep 400 300
            }
        } else {
            Start-Sleep -Milliseconds 200
        }
    }
}
