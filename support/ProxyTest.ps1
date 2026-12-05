# TDLib tests a Telegram request via each proxy without signing in.
function Initialize-ProxyTester {
    if (![Environment]::Is64BitProcess) { throw 'Для подбора нужен 64-разрядный PowerShell (Windows x64).' }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class TdProxyTest {
    [DllImport("kernel32", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern IntPtr LoadLibraryEx(string file, IntPtr reserved, uint flags);
    [DllImport("tdjson", CallingConvention=CallingConvention.Cdecl)]
    public static extern int td_create_client_id();
    [DllImport("tdjson", CallingConvention=CallingConvention.Cdecl)]
    public static extern void td_send(int client, string json);
    [DllImport("tdjson", CallingConvention=CallingConvention.Cdecl)]
    public static extern IntPtr td_receive(double timeout);
    [DllImport("tdjson", CallingConvention=CallingConvention.Cdecl)]
    public static extern IntPtr td_execute(string json);
}
'@
    $dll = Join-Path $PSScriptRoot 'tdlib\tdjson.dll'
    if ([TdProxyTest]::LoadLibraryEx($dll,[IntPtr]::Zero,0x1100) -eq [IntPtr]::Zero) {
        throw 'Не удалось загрузить TDLib. Скопируйте папку tdlib целиком и используйте Windows x64.'
    }
    [void][TdProxyTest]::td_execute('{"@type":"setLogVerbosityLevel","new_verbosity_level":0}')
    [TdProxyTest]::td_create_client_id()
}

function Send-ProxyCheck($client, $tag, $candidate, $timeout) {
    $request = @{
        '@type' = 'testProxy'
        '@extra' = $tag
        dc_id = 2
        timeout = $timeout
        proxy = @{
            '@type' = 'proxy'
            server = $candidate.Server
            port = $candidate.Port
            type = @{ '@type' = 'proxyTypeMtproto'; secret = $candidate.Secret }
        }
    }
    [TdProxyTest]::td_send($client, ($request | ConvertTo-Json -Compress -Depth 5))
}

function Invoke-ProxyChecks($client, $queue, $groups, $probe, $working, $parallel, $timeout) {
    $pending = @{}
    $deadlines = [Collections.Generic.Queue[object]]::new()
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $nextStatus = 0
    $submitted = 0
    $total = $queue.Count
    while ($working.Count -lt 5) {
        if ($probe) {
            $screened = $probe.Completed
            $screenDone = $screened -eq $groups.Count
            while (($index = $probe.TakeReady()) -ge 0) {
                foreach ($candidate in $groups[$index].Candidates) { $queue.Enqueue($candidate) }
            }
        } else {
            $screenDone = $true
        }
        while ($deadlines.Count -and $deadlines.Peek().Deadline -le $watch.ElapsedMilliseconds) {
            $pending.Remove($deadlines.Dequeue().Tag)
        }
        while ($queue.Count -and $pending.Count -lt $parallel) {
            $candidate = $queue.Dequeue()
            $tag = [guid]::NewGuid().ToString('N')
            $sent = $watch.ElapsedMilliseconds
            $request = @{ Tag = $tag; Candidate = $candidate; Sent = $sent; Deadline = $sent + ($timeout * 1000) + 250 }
            $pending[$tag] = $request
            $deadlines.Enqueue($request)
            Send-ProxyCheck $client $tag $candidate $timeout
            $submitted++
        }
        if ($screenDone -and !$pending.Count -and !$queue.Count) { break }
        if ($watch.ElapsedMilliseconds -ge $nextStatus) {
            if ($probe) {
                Send-Message P "Проверено $screened из $($groups.Count) адресов. Ищу ответ от Telegram."
            } else {
                Send-Message P "Запущено $submitted из $total повторных проверок. Ожидаю ответы от Telegram."
            }
            $nextStatus = $watch.ElapsedMilliseconds + 450
        }
        $ptr = [TdProxyTest]::td_receive(0.05)
        if ($ptr -eq [IntPtr]::Zero) { continue }
        $reply = [Runtime.InteropServices.Marshal]::PtrToStringAnsi($ptr) | ConvertFrom-Json
        $tag = [string]$reply.'@extra'
        if (!$pending.ContainsKey($tag)) { continue }
        if ($reply.'@type' -eq 'ok') {
            $candidate = $pending[$tag].Candidate
            if ($working.Add($candidate.Link)) {
                $elapsed = [Math]::Max(1, $watch.ElapsedMilliseconds - $pending[$tag].Sent)
                Send-Message L $candidate.Link $elapsed
            }
        }
        elseif ($reply.message -match 'initializ|setTdlibParameters|authorized|method not found') {
            throw "TDLib: $($reply.message)"
        }
        $pending.Remove($tag)
    }
}

function Find-WorkingLinks($records,$client) {
    $seen = [Collections.Generic.HashSet[string]]::new()
    $ordered = [Collections.Generic.List[object]]::new()
    $byEndpoint = @{}
    $groups = [Collections.Generic.List[object]]::new()
    foreach ($record in $records) {
        try { $candidate = ConvertTo-Candidate $record }
        catch { continue }
        if (!$seen.Add((Get-CandidateKey $candidate))) { continue }
        $ordered.Add($candidate)
        $endpoint = '{0}:{1}' -f $candidate.Server,$candidate.Port
        if (!$byEndpoint.ContainsKey($endpoint)) {
            $group = @{ Host = $candidate.Server; Port = $candidate.Port; Candidates = [Collections.Generic.List[object]]::new() }
            $byEndpoint[$endpoint] = $group
            $groups.Add($group)
        }
        $byEndpoint[$endpoint].Candidates.Add($candidate)
    }
    if (!$groups.Count) { return 0 }

    Add-Type -Path (Join-Path $PSScriptRoot 'TcpProbeQueue.cs')
    $hosts = [string[]]@($groups | ForEach-Object { $_.Host })
    $ports = [int[]]@($groups | ForEach-Object { $_.Port })
    $queue = [Collections.Generic.Queue[object]]::new()
    $working = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $probe = [TcpProbeQueue]::new($hosts, $ports, 128, 1200)
    try { Invoke-ProxyChecks $client $queue $groups $probe $working 64 5 }
    finally { $probe.Stop() }

    if ($working.Count -lt 5) {
        foreach ($candidate in $ordered) {
            if (!$working.Contains($candidate.Link)) { $queue.Enqueue($candidate) }
        }
        Invoke-ProxyChecks $client $queue $null $null $working 96 15
    }
    return $working.Count
}
