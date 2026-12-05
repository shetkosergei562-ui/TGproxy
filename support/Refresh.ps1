param(
    [Parameter(Mandatory)]
    [ValidateSet('PrepareFirst','PrepareWorking','Check','Apply')]
    [string]$Operation
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Send-Message($kind, $message, $duration) {
    $payload = $message -replace '[\r\n\t]+',' '
    if ($null -ne $duration) { $payload += "`t$duration" }
    [Console]::WriteLine("{0}`t{1}", $kind, $payload)
}

function Wait-For($action, $failure) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        try { $found = & $action; if ($found) { return $found } }
        catch [Windows.Automation.ElementNotAvailableException] {}
        Start-Sleep -Milliseconds 180
    } while ($timer.Elapsed.TotalSeconds -lt 12)
    throw $failure
}

function Get-ProxyDialog {
    foreach ($proc in (Get-Process Telegram -ErrorAction SilentlyContinue)) {
        if ($proc.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        $window = [Windows.Automation.AutomationElement]::FromHandle($proc.MainWindowHandle)
        $label = $window.FindFirst(4, $proxyBoxCondition)
        if ($label -and !$label.Current.IsOffscreen) {
            $script:telegramId = $proc.Id
            return $walker.GetParent($label)
        }
    }
}

function Open-ProxyDialog {
    $dialog = Get-ProxyDialog
    if ($dialog) { return $dialog }
    try { Start-Process 'tg://settings/proxy' }
    catch {
        if (!(Get-Process Telegram -ErrorAction SilentlyContinue)) {
            throw 'Откройте Telegram Desktop и повторите.'
        }
    }
    # Older clients sometimes ignore a repeated settings link. Navigate the
    # existing Telegram window using its own accessibility controls instead.
    Start-Sleep -Milliseconds 700
    $visited = @{}
    Wait-For {
        $dialog = Get-ProxyDialog
        if ($dialog) { return $dialog }
        $proc = Get-Process Telegram -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1
        if (!$proc) { return }
        $win = [Windows.Automation.AutomationElement]::FromHandle($proc.MainWindowHandle)
        foreach ($label in 'Тип соединения','Connection type','Продвинутые настройки','Advanced','Настройки','Settings','Главное меню','Open menu','Main menu') {
            if ($visited[$label]) { continue }
            $byName = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$label)
            $control = $win.FindAll(4,$byName) | Where-Object {
                !$_.Current.IsOffscreen -and $_.Current.ClassName -in 'class Ui::SettingsButton','class Ui::IconButton','class Ui::SideBarButton'
            } | Select-Object -First 1
            if ($control) {
                $visited[$label] = $true
                Invoke-Control $control
                Start-Sleep -Milliseconds 450
                return
            }
        }
    } 'Не удалось открыть настройки прокси. Откройте в Telegram «Настройки → Продвинутые настройки → Тип соединения» и повторите.'
}

function Invoke-Control($element) {
    $element.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Find-Button($dialog, $pattern) {
    foreach ($child in $dialog.FindAll(2, $any)) {
        if ($child.Current.AutomationId -match $pattern -and !$child.Current.IsOffscreen) { return $child }
    }
}

function Get-MenuEntries {
    $popup = [Windows.Automation.AutomationElement]::FocusedElement
    if ($popup -and $popup.Current.ProcessId -eq $telegramId -and $popup.Current.ClassName -eq 'class Ui::PopupMenu') {
        return $popup.FindAll(4, $menuCondition)
    }
}

function Open-ProxyMenu($dialog) {
    $button = Find-Button $dialog 'BoxLayerWidget\.class Ui::IconButton$'
    if (!$button) { throw 'Не найдена кнопка меню настроек прокси.' }
    $shell = New-Object -ComObject WScript.Shell
    [void]$shell.AppActivate([int]$telegramId)
    Start-Sleep -Milliseconds 250
    $focus = [Windows.Automation.AutomationElement]::FocusedElement
    if (!$focus -or $focus.Current.ProcessId -ne $telegramId -or $focus.Current.ClassName -ne 'class Ui::PopupMenu') {
        Invoke-Control $button
    }
    Wait-For {
        $entries = @(Get-MenuEntries)
        $import = @($entries | Where-Object { $_.Current.Name -match 'буфер|clipboard' })
        if ($import.Count -eq 1) {
            $remove = @($entries | Where-Object { $_.Current.Name -match '^(Удалить вс[её]|Delete all|Remove all)$' })
            return @{ Import = $import[0]; Remove = $remove | Select-Object -First 1 }
        }
    } 'Не удалось распознать меню импорта Telegram (поддерживаются русский и английский).'
}

function Get-Rows($dialog) {
    @($dialog.FindAll(4,$any) | Where-Object { $_.Current.AutomationId -match '::ProxyRow$' }).Count
}

function Get-CustomMode($dialog) {
    $mode = $dialog.FindAll(4,$any) | Where-Object {
        $_.Current.AutomationId -match 'ProxiesBox.*Radioenum.*>$' -and
        $_.Current.Name -match '^(Использовать собственный прокси|Use custom proxy)$'
    } | Select-Object -First 1
    if (!$mode) { throw 'Не найден переключатель «Использовать собственный прокси».' }
    return $mode
}

function Test-CustomMode($element) {
    return $element.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -eq [Windows.Automation.ToggleState]::On
}

function Close-ProxyDialog($dialog) {
    $close = $dialog.FindAll(2,$any) | Where-Object { $_.Current.Name -in 'Закрыть','Close' } | Select-Object -First 1
    if (!$close) { throw 'Не найдена кнопка закрытия списка.' }
    Invoke-Control $close
    [void](Wait-For { !(Get-ProxyDialog) } 'Окно настроек осталось открытым.')
}

function ConvertTo-Candidate($link) {
    if ($link -cnotmatch '^https://t\.me/proxy\?server=([a-zA-Z0-9.-]+)&port=(\d{1,5})&secret=([A-Za-z0-9_-]+={0,2})$') {
        throw 'Формат списка GitHub изменился.'
    }
    $server = $Matches[1]
    $port = [int]$Matches[2]
    $secret = $Matches[3]
    if ($port -lt 1 -or $port -gt 65535) { throw 'Некорректный порт.' }
    if ($secret -cmatch '^(?:[a-fA-F0-9]{2})+$') {
        $hex = $secret.ToLowerInvariant()
    } else {
        $base = $secret.Replace('-','+').Replace('_','/').TrimEnd('=')
        $bytes = [Convert]::FromBase64String($base.PadRight(4 * [Math]::Ceiling($base.Length / 4),'='))
        $hex = [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
    }
    if ($hex -notmatch '^(?:[0-9a-f]{32}|dd[0-9a-f]{32}|ee[0-9a-f]{32}(?:[0-9a-f]{2})+)$') {
        throw 'Некорректный ключ в списке GitHub.'
    }
    [pscustomobject]@{ Link = $link; Server = $server; Port = $port; Secret = $hex }
}

function Read-PublicList {
    Send-Message P 'Загружаю список с GitHub…'
    $source = 'https://raw.githubusercontent.com/tgmtproxy/mtproxy/main/proxies.txt'
    try { $body = (Invoke-WebRequest $source -UseBasicParsing -TimeoutSec 25).Content }
    catch { throw "Не удалось загрузить список с GitHub. $($_.Exception.Message)" }
    $body -split '\r?\n' | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and !$_.StartsWith('#') }
}

function Get-CandidateKey($candidate) {
    '{0}:{1}/{2}' -f $candidate.Server.ToLowerInvariant(),$candidate.Port,$candidate.Secret
}

function Assert-FiveLinks($links) {
    if ($links.Count -ne 5) { throw 'Требуется пять ссылок MTProxy.' }
    $keys = @(foreach ($link in $links) { Get-CandidateKey (ConvertTo-Candidate $link) })
    if (@($keys | Select-Object -Unique).Count -ne 5) { throw 'В наборе есть повторяющиеся прокси.' }
}

function Update-Telegram($links) {
    Add-Type -AssemblyName UIAutomationClient,System.Windows.Forms
    $any = [Windows.Automation.Condition]::TrueCondition
    $walker = [Windows.Automation.TreeWalker]::ControlViewWalker
    $proxyBoxCondition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ClassNameProperty,"class ``anonymous namespace'::ProxiesBox")
    $menuCondition = [Windows.Automation.OrCondition]::new(
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::MenuItem),
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Button))
    $mutex = [Threading.Mutex]::new($false,'Local\TGproxyRefresh')
    try {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'Другой запуск TGproxy уже работает с Telegram.' }
        Send-Message P 'Открываю настройки прокси в Telegram…'
        $dialog = Open-ProxyDialog
        [void](Test-CustomMode (Get-CustomMode $dialog))
        $count = Get-Rows $dialog
        $menu = Open-ProxyMenu $dialog
        if ($count -and !$menu.Remove) { throw 'Не найдена команда удаления сохранённых прокси.' }
        if ($Operation -eq 'Check') {
            [Windows.Forms.SendKeys]::SendWait('{ESC}')
            Send-Message S 'Настройки и команда импорта доступны.'
            return
        }
        $batch = $links -join [Environment]::NewLine
        # Ensure the clipboard is writable before touching the list.
        [Windows.Forms.Clipboard]::SetDataObject($batch, $true, 10, 50)
        if ($count) {
            Send-Message P 'Удаляю сохранённые прокси…'
            $script:replaceStarted = $true
            Invoke-Control $menu.Remove
            [void](Wait-For { (Get-Rows $dialog) -eq 0 } 'Telegram не подтвердил очистку списка.')
            Close-ProxyDialog $dialog
            $dialog = Open-ProxyDialog
            if ((Get-Rows $dialog) -ne 0) { throw 'Telegram не сохранил очистку списка.' }
            $menu = Open-ProxyMenu $dialog
        }
        if ([Windows.Forms.Clipboard]::GetText() -cne $batch) {
            [Windows.Forms.Clipboard]::SetDataObject($batch, $true, 10, 50)
        }
        Send-Message P 'Добавляю пять прокси…'
        $script:replaceStarted = $true
        Invoke-Control $menu.Import
        [void](Wait-For { (Get-Rows $dialog) -eq 5 } 'Telegram не подтвердил импорт всех пяти прокси.')
        $mode = Get-CustomMode $dialog
        if (!(Test-CustomMode $mode)) { Invoke-Control $mode }
        [void](Wait-For { Test-CustomMode (Get-CustomMode $dialog) } 'Не удалось включить собственный прокси.')
        Close-ProxyDialog $dialog
        $dialog = Open-ProxyDialog
        if ((Get-Rows $dialog) -ne 5 -or !(Test-CustomMode (Get-CustomMode $dialog))) {
            throw 'Telegram не сохранил список или режим собственного прокси.'
        }
        Send-Message S 'В Telegram сохранены пять прокси и включён собственный прокси.'
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

try {
    switch ($Operation) {
        'Check' { Update-Telegram; break }
        'Apply' {
            $links = @([Console]::In.ReadToEnd() -split '\r?\n' | Where-Object { $_ })
            Assert-FiveLinks $links
            Update-Telegram $links
            break
        }
        default {
            $records = @(Read-PublicList)
            if ($Operation -eq 'PrepareWorking') {
                . (Join-Path $PSScriptRoot 'ProxyTest.ps1')
                Send-Message P 'Запускаю проверку через Telegram…'
                $count = Find-WorkingLinks $records (Initialize-ProxyTester)
                if (!$count) { throw 'Ни один прокси из списка не ответил. Можно попробовать быстрый режим.' }
                if ($count -eq 5) {
                    $result = 'Пять прокси ответили на запрос через Telegram.'
                } else {
                    $result = "Из всего списка ответили $count. Найденные прокси можно открыть по одному."
                }
            } else {
                $links = @($records | Select-Object -First 5)
                Assert-FiveLinks $links
                foreach ($link in $links) { Send-Message L $link }
                $result = 'Загружены первые пять ссылок из списка.'
            }
            Send-Message S $result
        }
    }
} catch {
    $message = $_.Exception.Message
    if ($script:replaceStarted) { $message += ' Список мог измениться. Подготовленные ссылки доступны в TGproxy.' }
    Send-Message E $message
    exit 1
}
