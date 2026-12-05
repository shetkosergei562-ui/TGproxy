using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

[assembly: AssemblyTitle("TGproxy")]
[assembly: AssemblyDescription("Прокси для Telegram Desktop")]
[assembly: AssemblyProduct("TGproxy")]
[assembly: AssemblyVersion("2.0.0.0")]

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        using (var window = new ProxyWindow())
            Application.Run(window);
    }
}

internal sealed class ProxyWindow : Form
{
    private static readonly Color Ink = Color.FromArgb(22, 40, 60);
    private static readonly Color Muted = Color.FromArgb(72, 94, 116);
    private static readonly Color Surface = Color.FromArgb(244, 248, 252);
    private static readonly Color Blue = Color.FromArgb(0, 94, 156);
    private static readonly Color Green = Color.FromArgb(22, 103, 66);
    private static readonly Color Red = Color.FromArgb(161, 46, 39);

    private readonly ComboBox mode;
    private readonly Label status;
    private readonly Label count;
    private readonly Label elapsed;
    private readonly ProgressBar progress;
    private readonly ListView preview;
    private readonly ToolTip details = new ToolTip();
    private readonly Stopwatch searchTime = new Stopwatch();
    private readonly System.Windows.Forms.Timer clock = new System.Windows.Forms.Timer { Interval = 250 };
    private readonly Button prepare;
    private readonly Button stop;
    private readonly Button copy;
    private readonly Button apply;
    private readonly Button connect;
    private readonly LinkLabel check;
    private string[] links = new string[0];
    private string operation;
    private CancellationTokenSource cancellation;

    internal ProxyWindow()
    {
        SuspendLayout();
        Text = "TGproxy";
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        AccessibleDescription = "Подбор и обновление прокси Telegram Desktop";
        StartPosition = FormStartPosition.CenterScreen;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        BackColor = Color.White;
        ForeColor = Ink;
        Font = new Font("Segoe UI", 9F);
        AutoScaleDimensions = new SizeF(96F, 96F);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(680, 566);

        var header = new Panel { BackColor = Ink, Bounds = new Rectangle(0, 0, 680, 96), TabStop = false };
        var emblem = new PictureBox
        {
            Image = Icon.ToBitmap(),
            SizeMode = PictureBoxSizeMode.Zoom,
            Bounds = new Rectangle(23, 26, 44, 44),
            TabStop = false
        };
        header.Controls.Add(emblem);
        header.Controls.Add(LabelAt("TGproxy", 80, 15, 500, 40, Color.White, 23, true));
        header.Controls.Add(LabelAt("Прокси для Telegram Desktop", 82, 57, 496, 23, Color.FromArgb(193, 216, 235), 10, false));
        Controls.Add(header);

        Controls.Add(LabelAt("&Режим поиска", 24, 115, 420, 22, Ink, 11, true));
        mode = new ComboBox
        {
            Bounds = new Rectangle(24, 153, 358, 28),
            DropDownStyle = ComboBoxStyle.DropDownList,
            AccessibleName = "Режим подготовки",
            Font = new Font("Segoe UI", 10F)
        };
        mode.Items.AddRange(new object[] { "Найти рабочие прокси", "Загрузить первые пять без проверки" });
        mode.SelectedIndex = 0;
        Controls.Add(mode);

        prepare = ButtonAt("&Начать поиск", 503, 146, 153, true);
        stop = ButtonAt("&Остановить", 394, 146, 97, false);
        check = new LinkLabel
        {
            Bounds = new Rectangle(449, 104, 207, 35),
            Text = "Проверить &Telegram",
            LinkColor = Blue,
            ActiveLinkColor = Ink,
            VisitedLinkColor = Blue,
            TextAlign = ContentAlignment.MiddleRight
        };
        Controls.AddRange(new Control[] { prepare, stop, check });

        var activity = new Panel { BackColor = Surface, Bounds = new Rectangle(24, 200, 632, 83), TabStop = false };
        status = LabelAt("", 12, 13, 530, 47, Muted, 10, false);
        status.AccessibleName = "Ход работы";
        activity.Controls.Add(status);
        elapsed = LabelAt("", 550, 13, 68, 25, Muted, 10, true);
        elapsed.AccessibleName = "Прошедшее время";
        elapsed.TextAlign = ContentAlignment.TopRight;
        activity.Controls.Add(elapsed);
        progress = new ProgressBar
        {
            Bounds = new Rectangle(12, 65, 608, 5),
            Style = ProgressBarStyle.Marquee,
            MarqueeAnimationSpeed = 25,
            AccessibleName = "Операция выполняется",
            Visible = false
        };
        activity.Controls.Add(progress);
        Controls.Add(activity);

        Controls.Add(LabelAt("Прокси", 24, 305, 380, 29, Ink, 13, true));
        count = LabelAt("", 467, 310, 189, 23, Muted, 9, true);
        count.TextAlign = ContentAlignment.TopRight;
        Controls.Add(count);
        preview = new ListView
        {
            Bounds = new Rectangle(24, 337, 632, 151),
            BackColor = Color.White,
            ForeColor = Ink,
            BorderStyle = BorderStyle.FixedSingle,
            Font = new Font("Segoe UI", 10F),
            View = View.Details,
            FullRowSelect = true,
            MultiSelect = false,
            HideSelection = false,
            HeaderStyle = ColumnHeaderStyle.Nonclickable,
            ShowItemToolTips = true,
            AccessibleName = "Адреса подготовленных прокси"
        };
        preview.Columns.Add("Сервер", 407);
        preview.Columns.Add("Порт", 76);
        preview.Columns.Add("Ответ", 145);
        Controls.Add(preview);
        copy = ButtonAt("&Копировать ссылки", 24, 508, 159, false);
        apply = ButtonAt("&Заменить список", 195, 508, 150, false);
        connect = ButtonAt("Открыть в Tele&gram", 406, 508, 250, true);
        Controls.AddRange(new Control[] { copy, apply, connect });

        mode.SelectedIndexChanged += delegate { ResetPreview(); };
        prepare.Click += async delegate
        {
            ResetPreview();
            await RunAsync(mode.SelectedIndex == 0 ? "PrepareWorking" : "PrepareFirst");
        };
        stop.Click += delegate { RequestCancellation(); };
        check.LinkClicked += async delegate { await RunAsync("Check"); };
        copy.Click += delegate { CopyLinks(links); };
        connect.Click += delegate { ConnectSelected(); };
        preview.SelectedIndexChanged += delegate { UpdateButtons(); };
        preview.DoubleClick += delegate { if (connect.Enabled) ConnectSelected(); };
        preview.KeyDown += delegate(object sender, KeyEventArgs e)
        {
            if (!connect.Enabled)
                return;
            if (e.KeyData == Keys.Enter)
            {
                e.SuppressKeyPress = true;
                ConnectSelected();
            }
            if (e.KeyData == (Keys.Control | Keys.C))
            {
                e.SuppressKeyPress = true;
                CopyLinks(new[] { links[preview.SelectedIndices[0]] });
            }
        };
        apply.Click += async delegate
        {
            var answer = MessageBox.Show(this,
                "Сохранённые прокси в Telegram будут удалены и заменены пятью подготовленными. Продолжить?",
                Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2);
            if (answer == DialogResult.Yes)
                await RunAsync("Apply");
        };
        FormClosing += OnWindowClosing;
        clock.Tick += delegate { UpdateElapsed(); };
        details.SetToolTip(copy, "Копировать все ссылки. Ctrl+C в списке копирует выбранную.");
        details.SetToolTip(apply, "Заменить сохранённые прокси в Telegram всеми пятью из списка.");
        ResetPreview();
        ResumeLayout(false);
    }

    private static Label LabelAt(string value, int x, int y, int width, int height, Color color, float points, bool bold)
    {
        return new Label
        {
            Text = value, Bounds = new Rectangle(x, y, width, height), ForeColor = color,
            Font = new Font("Segoe UI", points, bold ? FontStyle.Bold : FontStyle.Regular),
            TextAlign = ContentAlignment.TopLeft
        };
    }

    private static Button ButtonAt(string value, int x, int y, int width, bool primary)
    {
        Color background = primary ? Blue : Surface;
        Color foreground = primary ? Color.White : Ink;
        Color border = primary ? Blue : Color.FromArgb(185, 201, 218);
        var button = new Button
        {
            Text = value, Bounds = new Rectangle(x, y, width, 37),
            BackColor = background, ForeColor = foreground,
            Cursor = Cursors.Hand, FlatStyle = FlatStyle.Flat, UseVisualStyleBackColor = false
        };
        button.FlatAppearance.BorderColor = border;
        button.FlatAppearance.MouseOverBackColor = primary ? Color.FromArgb(0, 75, 125) : Color.FromArgb(228, 239, 249);
        button.EnabledChanged += delegate
        {
            button.BackColor = button.Enabled ? background : Color.FromArgb(238, 242, 246);
            button.ForeColor = button.Enabled ? foreground : Muted;
            button.FlatAppearance.BorderColor = button.Enabled ? border : Color.FromArgb(214, 224, 233);
            button.Cursor = button.Enabled ? Cursors.Hand : Cursors.Default;
        };
        return button;
    }

    private void ResetPreview()
    {
        links = new string[0];
        preview.Items.Clear();
        prepare.Text = mode.SelectedIndex == 0 ? "&Начать поиск" : "&Загрузить ссылки";
        searchTime.Reset();
        UpdateElapsed();
        SetStatus(mode.SelectedIndex == 0
            ? "Проверка идёт через Telegram. Можно открыть первый ответивший прокси, пока поиск продолжается."
            : "Первые пять ссылок загрузятся из публичного списка без проверки соединения.", Muted);
        UpdateButtons();
    }

    private void SetStatus(string message, Color color)
    {
        status.ForeColor = color;
        status.Text = message;
        details.SetToolTip(status, message);
        status.AccessibleDescription = message;
    }

    private void UpdateButtons()
    {
        bool idle = operation == null;
        mode.Enabled = idle;
        prepare.Enabled = idle;
        check.Enabled = idle;
        stop.Enabled = !idle && operation != "Apply" && !cancellation.IsCancellationRequested;
        copy.Enabled = (idle || operation == "PrepareWorking") && links.Length != 0;
        apply.Enabled = idle && links.Length == 5;
        connect.Enabled = copy.Enabled && preview.SelectedIndices.Count != 0;
        progress.Visible = !idle;
        count.Text = links.Length + (mode.SelectedIndex == 0 ? " из 5 ответили" : " из 5 загружено");
        CancelButton = stop.Enabled ? stop : null;
        AcceptButton = idle ? (connect.Enabled ? connect : prepare) : null;
    }

    private void UpdateElapsed()
    {
        elapsed.Text = searchTime.ElapsedMilliseconds == 0 && !searchTime.IsRunning
            ? "" : searchTime.Elapsed.ToString(@"mm\:ss");
    }

    private void RequestCancellation()
    {
        cancellation.Cancel();
        SetStatus("Останавливаю операцию…", Muted);
        UpdateButtons();
    }

    private void OnWindowClosing(object sender, FormClosingEventArgs e)
    {
        if (operation == "Apply" && e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            SetStatus("Подождите, пока Telegram закончит замену прокси.", Muted);
        }
        else if (operation != null && operation != "Apply")
        {
            cancellation.Cancel();
        }
    }

    private async Task RunAsync(string action)
    {
        operation = action;
        cancellation = new CancellationTokenSource();
        var token = cancellation.Token;
        UpdateButtons();
        SetStatus("Запускаю операцию…", Muted);
        searchTime.Restart();
        UpdateElapsed();
        clock.Start();

        try
        {
            var updates = new Progress<string>(message =>
            {
                if (operation != action || token.IsCancellationRequested)
                    return;
                if (message.StartsWith("L\t", StringComparison.Ordinal))
                    ShowLinks(message.Substring(2));
                else
                    SetStatus(message, Muted);
            });
            var result = await Task.Run(() => ProxyWorker.Run(action, links, updates, token));
            token.ThrowIfCancellationRequested();
            SetStatus(result.Message, Green);
        }
        catch (OperationCanceledException)
        {
            SetStatus(action != "PrepareWorking" || links.Length == 0 ? "Операция отменена." :
                "Поиск остановлен. Можно открыть любой из найденных прокси.", Muted);
        }
        catch (Exception error)
        {
            SetStatus(error.Message, Red);
        }
        finally
        {
            clock.Stop();
            searchTime.Stop();
            UpdateElapsed();
            operation = null;
            cancellation.Dispose();
            cancellation = null;
            UpdateButtons();
        }
    }

    private void ShowLinks(string payload)
    {
        string[] entry = payload.Split('\t');
        string link = entry[0];
        string[] query = new Uri(link).Query.TrimStart('?').Split('&');
        string server = query[0].Substring("server=".Length);
        string port = query[1].Substring("port=".Length);
        string response = entry.Length > 1 ? entry[1] + " мс" : "Без проверки";
        Array.Resize(ref links, links.Length + 1);
        links[links.Length - 1] = link;
        var row = new ListViewItem(new[] { server, port, response }) { ToolTipText = server + ":" + port };
        preview.Items.Add(row);
        if (preview.SelectedIndices.Count == 0)
            row.Selected = true;
        UpdateButtons();
    }

    private void CopyLinks(string[] selectedLinks)
    {
        try
        {
            Clipboard.SetDataObject(string.Join(Environment.NewLine, selectedLinks), true, 10, 50);
            SetStatus(selectedLinks.Length == 1 ? "Ссылка скопирована." : "Ссылки скопированы.", Green);
        }
        catch (ExternalException)
        {
            SetStatus("Буфер обмена занят. Нажмите «Копировать ссылки» ещё раз.", Red);
        }
    }

    private void ConnectSelected()
    {
        string link = links[preview.SelectedIndices[0]];
        try
        {
            using (Process.Start(new ProcessStartInfo("tg://proxy" + new Uri(link).Query) { UseShellExecute = true }))
            {
                SetStatus("Подтвердите подключение в Telegram. При необходимости выберите другой адрес.", Green);
            }
        }
        catch (Win32Exception)
        {
            SetStatus("Windows не открыла ссылку в Telegram Desktop. Можно скопировать ссылки и открыть их вручную.", Red);
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            clock.Dispose();
            details.Dispose();
        }
        base.Dispose(disposing);
    }
}

internal sealed class WorkerResult
{
    internal readonly List<string> Links = new List<string>();
    internal string Message;
}

internal static class ProxyWorker
{
    internal static WorkerResult Run(string operation, string[] links, IProgress<string> progress, CancellationToken token)
    {
        string script = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "support", "Refresh.ps1");
        if (!File.Exists(script))
            throw new InvalidOperationException("Рядом с TGproxy.exe нужна папка support из комплекта.");
        var start = new ProcessStartInfo
        {
            FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
            Arguments = "-NoLogo -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File \"" + script + "\" -Operation " + operation,
            WorkingDirectory = Path.GetDirectoryName(script),
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };

        var result = new WorkerResult();
        var stderr = new StringBuilder();
        string failure = null;

        using (var worker = new Process { StartInfo = start })
        {
            worker.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e)
            {
                string line = e.Data;
                if (string.IsNullOrEmpty(line) || line.Length < 3 || line[1] != '\t')
                    return;
                string payload = line.Substring(2);
                switch (line[0])
                {
                    case 'P': progress.Report(payload); break;
                    case 'L':
                        result.Links.Add(payload);
                        progress.Report(line);
                        break;
                    case 'S': result.Message = payload; break;
                    case 'E': failure = payload; break;
                }
            };
            worker.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e)
            {
                if (e.Data != null)
                    stderr.AppendLine(e.Data);
            };

            token.ThrowIfCancellationRequested();
            worker.Start();
            worker.BeginOutputReadLine();
            worker.BeginErrorReadLine();
            using (token.Register(() => Stop(worker)))
            {
                try
                {
                    if (operation == "Apply")
                        worker.StandardInput.WriteLine(string.Join(Environment.NewLine, links));
                    worker.StandardInput.Close();
                }
                catch (IOException)
                {
                    // Read the worker's error if it exited while stdin was open.
                }
                worker.WaitForExit();
                token.ThrowIfCancellationRequested();
            }
            if (worker.ExitCode != 0 || result.Message == null ||
                (operation == "PrepareFirst" && result.Links.Count != 5) ||
                (operation == "PrepareWorking" && result.Links.Count == 0))
            {
                string details = stderr.ToString().Trim();
                throw new InvalidOperationException(failure ??
                    (details.Length == 0 ? "TGproxy не получил результат от PowerShell." : details));
            }
        }
        return result;
    }

    private static void Stop(Process worker)
    {
        try { if (!worker.HasExited) worker.Kill(); }
        catch (InvalidOperationException) { }
        catch (Win32Exception) { }
    }
}
