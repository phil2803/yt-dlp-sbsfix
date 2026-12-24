# sbs_gui.ps1 - window version of the SBS / iView / ABC Listen / YouTube downloader.
# Start it with sbs_gui.bat.
#
# The window only collects links and shows progress. The work is done by the
# same scripts the menu uses, run hidden in the background:
#   scrape_sbs.ps1    turns a series, collection, program or channel into episodes
#   list_sbs.ps1      reads what's new on SBS
#   list_iview.ps1    reads what's new on iView
#   download_sbs.ps1  downloads the queue (sbs_queue.txt)
#   get_tools.ps1     fetches yt-dlp, ffmpeg and deno if they are missing
# BBC needs a UK VPN, so it stays in the menu.
#
# Keep this file plain ASCII: PowerShell 5.1 misreads anything else.

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Data
trap {
    [void][System.Windows.MessageBox]::Show("$_`n`n$($_.InvocationInfo.PositionMessage)", "SBS downloader could not start")
    exit 1
}

# Gives the window its own taskbar button instead of PowerShell's, so it can be
# pinned. A shortcut for pinning needs the same ID (System.AppUserModel.ID).
try {
    Add-Type -Namespace SbsGui -Name Shell -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);'
    [void][SbsGui.Shell]::SetCurrentProcessExplicitAppUserModelID('phil2803.SbsDownloader')
} catch { }

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$queueFile = Join-Path $scriptDir "sbs_queue.txt"
$runFile   = Join-Path $scriptDir "sbs_gui_run_$PID.tmp"
$pickFile  = Join-Path $scriptDir "sbs_gui_pick_$PID.tmp"
$namesFile = Join-Path $scriptDir "sbs_gui_names.txt"
$archive   = Join-Path $scriptDir "downloaded.txt"
$cacheFile = Join-Path $scriptDir "sbs_cache.json"
$iviewFile = Join-Path $scriptDir "iview_cache.json"
$loginFile = Join-Path $scriptDir "sbs_login.xml"
$utf8      = New-Object Text.UTF8Encoding $false
$ansi      = [Text.Encoding]::Default      # what Get-Content / Add-Content use for the queue

# All lines of a file, even while a download or an editor has it open.
function Read-Lines($path, $encoding = $utf8) {
    $fs = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
    $sr = New-Object IO.StreamReader($fs, $encoding)
    try { while ($null -ne ($l = $sr.ReadLine())) { $l } } finally { $sr.Dispose() }
}

# ---------------------------------------------------------------- window layout
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="SBS downloader" Width="1040" Height="720" MinWidth="760" MinHeight="480"
        WindowStartupLocation="CenterScreen" AllowDrop="True" FontSize="14" Background="#F4F5F7">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Padding" Value="4"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <Style TargetType="DataGrid">
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="IsReadOnly" Value="True"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="GridLinesVisibility" Value="Horizontal"/>
      <Setter Property="HorizontalGridLinesBrush" Value="#E3E5E8"/>
      <Setter Property="Background" Value="White"/>
      <Setter Property="RowHeight" Value="28"/>
      <Setter Property="CanUserReorderColumns" Value="False"/>
      <Setter Property="SelectionUnit" Value="FullRow"/>
      <Setter Property="ClipboardCopyMode" Value="ExcludeHeader"/>
    </Style>
    <Style TargetType="DataGridCell">
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="4,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridCell">
            <Border Background="{TemplateBinding Background}" Padding="6,0">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsSelected" Value="True">
          <Setter Property="Background" Value="#BFDDFF"/>
          <Setter Property="Foreground" Value="Black"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <DataTemplate x:Key="TickBox">
      <CheckBox IsChecked="{Binding Tick, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                Focusable="False" HorizontalAlignment="Center" VerticalAlignment="Center"/>
    </DataTemplate>
  </Window.Resources>
  <DockPanel Margin="12">
    <Border x:Name="AdminBar" DockPanel.Dock="Top" Background="#FFF4CE" Padding="10,6" Margin="0,0,0,10" Visibility="Collapsed">
      <DockPanel>
        <Button x:Name="AdminButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="Reopen nor_mally"/>
        <TextBlock TextWrapping="Wrap" VerticalAlignment="Center"
          Text="This window is running as administrator, so Windows blocks links dragged from your browser. Ctrl+V still works."/>
      </DockPanel>
    </Border>
    <Border x:Name="UpdateBar" DockPanel.Dock="Top" Background="#DFF0FF" Padding="10,6" Margin="0,0,0,10" Visibility="Collapsed">
      <DockPanel>
        <Button x:Name="UpdateAppButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="Open download page (_b)"/>
        <Button x:Name="UpdateYtButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="Update _yt-dlp"/>
        <TextBlock x:Name="UpdateText" TextWrapping="Wrap" VerticalAlignment="Center"/>
      </DockPanel>
    </Border>
    <DockPanel DockPanel.Dock="Top" Margin="0,0,0,4">
      <Button x:Name="PasteButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="_Paste"/>
      <Button x:Name="AddButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="_Add"/>
      <Label Content="_Link:" Target="{Binding ElementName=LinkBox}" Padding="0,5,8,5"/>
      <TextBox x:Name="LinkBox" AutomationProperties.Name="Link"/>
    </DockPanel>
    <TextBlock DockPanel.Dock="Top" Foreground="#5A6068" Margin="0,0,0,10" TextWrapping="Wrap"
      Text="Drag a link from your browser onto this window, or copy it and press Ctrl+V. SBS On Demand, ABC iView, ABC Listen and YouTube."/>
    <DockPanel DockPanel.Dock="Bottom" Margin="0,10,0,0">
      <Button x:Name="CancelButton" DockPanel.Dock="Right" Margin="8,0,0,0" Content="Cancel (Esc)" Visibility="Collapsed"/>
      <ProgressBar x:Name="BusyBar" DockPanel.Dock="Right" Width="140" Height="14" IsIndeterminate="True" Visibility="Hidden"/>
      <TextBlock x:Name="StatusText" TextWrapping="Wrap" VerticalAlignment="Center" AutomationProperties.Name="Status"/>
    </DockPanel>
    <TabControl x:Name="Tabs" Background="White">
      <TabItem x:Name="NewTab" Header="_What's new" Padding="14,5">
        <DockPanel Margin="10">
          <WrapPanel DockPanel.Dock="Top" Margin="0,0,0,2">
            <Label Content="_Find:" Target="{Binding ElementName=FindBox}" Padding="0,5,8,5"/>
            <TextBox x:Name="FindBox" Width="200" Margin="0,0,16,6" AutomationProperties.Name="Find"/>
            <Label Content="_Site:" Target="{Binding ElementName=SiteBox}" Padding="0,5,8,5"/>
            <ComboBox x:Name="SiteBox" Width="130" Margin="0,0,16,6" VerticalContentAlignment="Center" AutomationProperties.Name="Site">
              <ComboBoxItem Content="SBS and iView" Tag="" IsSelected="True"/>
              <ComboBoxItem Content="SBS" Tag="SBS"/>
              <ComboBoxItem Content="iView" Tag="iView"/>
            </ComboBox>
            <Label Content="Add_ed:" Target="{Binding ElementName=PeriodBox}" Padding="0,5,8,5"/>
            <ComboBox x:Name="PeriodBox" Width="130" Margin="0,0,16,6" VerticalContentAlignment="Center" AutomationProperties.Name="Added">
              <ComboBoxItem Content="Last 2 days" Tag="2"/>
              <ComboBoxItem Content="Last week" Tag="7" IsSelected="True"/>
              <ComboBoxItem Content="Last month" Tag="31"/>
              <ComboBoxItem Content="Last 6 months" Tag="183"/>
              <ComboBoxItem Content="Last year" Tag="366"/>
              <ComboBoxItem Content="Any date" Tag="0"/>
              <ComboBoxItem Content="Coming up" Tag="-1"/>
            </ComboBox>
            <CheckBox x:Name="OlderBox" IsChecked="False" Margin="0,0,0,6" VerticalAlignment="Center"
              Content="Also show _older SBS series"
              ToolTip="Series SBS lists as recently added, often for a new season. SBS only gives the date the series first appeared."/>
          </WrapPanel>
          <DockPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
            <Button x:Name="NewAddButton" Content="Add _ticked to queue"/>
            <Button x:Name="NewOpenButton" Content="Open _in browser"/>
            <Button x:Name="RefreshButton" Content="_Refresh (F5)"/>
            <TextBlock x:Name="NewCount" VerticalAlignment="Center" Margin="8,0,0,0" Foreground="#5A6068" TextTrimming="CharacterEllipsis"/>
          </DockPanel>
          <DataGrid x:Name="NewGrid" AutomationProperties.Name="New titles">
            <DataGrid.Columns>
              <DataGridTemplateColumn Width="44" CellTemplate="{StaticResource TickBox}" SortMemberPath="Tick"/>
              <DataGridTextColumn Header="Added" Width="110" Binding="{Binding Date, StringFormat='d MMM yyyy'}" SortMemberPath="Date"/>
              <DataGridTextColumn Header="Title" Width="3*" MinWidth="140" Binding="{Binding Title}"/>
              <DataGridTextColumn Header="Site" Width="58" Binding="{Binding Site}"/>
              <DataGridTextColumn Header="Type" Width="84" Binding="{Binding Kind}"/>
              <DataGridTextColumn Header="Year" Width="56" Binding="{Binding Year}"/>
              <DataGridTextColumn Header="Note" Width="2*" MinWidth="130" Binding="{Binding Note}">
                <DataGridTextColumn.ElementStyle>
                  <Style TargetType="TextBlock">
                    <Setter Property="Margin" Value="2,0"/>
                    <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
                    <Setter Property="ToolTip" Value="{Binding Note}"/>
                    <Style.Triggers><DataTrigger Binding="{Binding Note}" Value=""><Setter Property="ToolTip" Value="{x:Null}"/></DataTrigger></Style.Triggers>
                  </Style>
                </DataGridTextColumn.ElementStyle>
              </DataGridTextColumn>
            </DataGrid.Columns>
          </DataGrid>
        </DockPanel>
      </TabItem>
      <TabItem x:Name="PickTab" Header="_Choose episodes" Padding="14,5" Visibility="Collapsed">
        <DockPanel Margin="10">
          <DockPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
            <Button x:Name="PickAddButton" Content="Add _ticked to queue"/>
            <Button x:Name="PickAllButton" Content="Tic_k all"/>
            <Button x:Name="PickNoneButton" Content="Tick _none"/>
            <Button x:Name="PickCancelButton" Content="Cancel (_x)"/>
            <TextBlock x:Name="PickCount" VerticalAlignment="Center" Margin="8,0,0,0" Foreground="#5A6068"/>
          </DockPanel>
          <DataGrid x:Name="PickGrid" AutomationProperties.Name="Episodes">
            <DataGrid.Columns>
              <DataGridTemplateColumn Width="44" CellTemplate="{StaticResource TickBox}" SortMemberPath="Tick"/>
              <DataGridTextColumn Header="Episode" Width="*" Binding="{Binding Title}"/>
              <DataGridTextColumn Header="Note" Width="170" Binding="{Binding Note}"/>
            </DataGrid.Columns>
          </DataGrid>
        </DockPanel>
      </TabItem>
      <TabItem x:Name="QueueTab" Header="_Queue" Padding="14,5">
        <Grid Margin="10">
          <Grid.RowDefinitions>
            <RowDefinition Height="3*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="1.2*"/>
          </Grid.RowDefinitions>
          <DataGrid x:Name="QueueGrid" CanUserSortColumns="False" AutomationProperties.Name="Queue">
            <DataGrid.RowStyle>
              <Style TargetType="DataGridRow">
                <Setter Property="ToolTip" Value="{Binding Detail}"/>
                <Style.Triggers><DataTrigger Binding="{Binding Detail}" Value=""><Setter Property="ToolTip" Value="{x:Null}"/></DataTrigger></Style.Triggers>
              </Style>
            </DataGrid.RowStyle>
            <DataGrid.ContextMenu>
              <ContextMenu>
                <MenuItem x:Name="MenuTick" Header="_Tick selected"/>
                <MenuItem x:Name="MenuUntick" Header="_Untick selected"/>
                <Separator/>
                <MenuItem x:Name="MenuRemove" Header="_Remove selected from queue"/>
              </ContextMenu>
            </DataGrid.ContextMenu>
            <DataGrid.Columns>
              <DataGridTemplateColumn Width="44" CellTemplate="{StaticResource TickBox}"/>
              <DataGridTextColumn Header="Title" Width="*" Binding="{Binding Title}"/>
              <DataGridTextColumn Header="Status" Width="110" Binding="{Binding Status}"/>
              <DataGridTemplateColumn Header="Progress" Width="130">
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate><ProgressBar Height="12" Maximum="100" Value="{Binding Pct, Mode=OneWay}"/></DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <DataGridTextColumn Header="Details" Width="280" Binding="{Binding Detail}"/>
            </DataGrid.Columns>
          </DataGrid>
          <WrapPanel Grid.Row="1" Margin="0,8,0,0">
            <Button x:Name="StartButton" Content="_Start downloading" FontWeight="SemiBold"/>
            <Button x:Name="StopButton" Content="St_op" IsEnabled="False"/>
            <Button x:Name="UpButton" Content="Move _up"/>
            <Button x:Name="DownButton" Content="Move _down"/>
            <Button x:Name="ClearButton" Content="Clear _finished"/>
            <Button x:Name="FolderButton" Content="Open folde_r"/>
          </WrapPanel>
          <WrapPanel Grid.Row="2" Margin="0,8,0,0">
            <Button x:Name="QueueAllButton" Content="Tic_k all"/>
            <Button x:Name="QueueNoneButton" Content="Tick _none"/>
            <Button x:Name="RemoveButton" Content="Remove selected (Del)"/>
            <TextBlock VerticalAlignment="Center" Margin="4,0,0,0" Foreground="#5A6068" Text="Shift+click or Shift+arrows selects a range, Ins ticks it."/>
          </WrapPanel>
          <TextBlock Grid.Row="3" Text="Log" Margin="0,10,0,4" Foreground="#5A6068"/>
          <TextBox x:Name="LogBox" Grid.Row="4" IsReadOnly="True" FontFamily="Consolas" FontSize="12" VerticalContentAlignment="Top"
                   VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" AutomationProperties.Name="Log"/>
        </Grid>
      </TabItem>
      <TabItem x:Name="SettingsTab" Header="Settin_gs" Padding="14,5">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="16" MaxWidth="720" HorizontalAlignment="Left" Width="720">
            <TextBlock Text="Where to save" FontWeight="SemiBold" Margin="0,0,0,8"/>
            <Grid x:Name="FolderGrid">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="150"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
            </Grid>
            <Button x:Name="SaveFoldersButton" Content="_Save folders" HorizontalAlignment="Left" Margin="150,4,0,0"/>
            <TextBlock Text="SBS On Demand login" FontWeight="SemiBold" Margin="0,24,0,4"/>
            <TextBlock x:Name="LoginText" Foreground="#5A6068" TextWrapping="Wrap" Margin="0,0,0,8"/>
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="150"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Label Content="_Email" Target="{Binding ElementName=UserBox}" Padding="0,5"/>
              <TextBox x:Name="UserBox" Grid.Column="1" Margin="0,0,0,8" AutomationProperties.Name="Email"/>
              <Label Content="Passwor_d" Grid.Row="1" Target="{Binding ElementName=PassBox}" Padding="0,5"/>
              <PasswordBox x:Name="PassBox" Grid.Row="1" Grid.Column="1" Padding="4" Margin="0,0,0,8" AutomationProperties.Name="Password"/>
            </Grid>
            <Button x:Name="SaveLoginButton" Content="Save log_in" HorizontalAlignment="Left" Margin="150,4,0,0"/>
          </StackPanel>
        </ScrollViewer>
      </TabItem>
      <TabItem x:Name="HelpTab" Header="_Help" Padding="14,5">
        <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="16" MaxWidth="760" HorizontalAlignment="Left">
            <TextBlock Text="How to use it" FontWeight="SemiBold" Margin="0,0,0,4"/>
            <TextBlock TextWrapping="Wrap" Margin="0,0,0,4" Text="1. On the Settings tab, choose where to save. For SBS, fill in your free On Demand login too."/>
            <TextBlock TextWrapping="Wrap" Margin="0,0,0,4" Text="2. Drag a link from your browser onto this window, or copy it and press Ctrl+V. You can also tick titles under What's new and add them. For a series, you choose the episodes."/>
            <TextBlock TextWrapping="Wrap" Text="3. On the Queue tab, press Start downloading. If you stop or close the window, it carries on from the same place next time."/>
            <TextBlock Text="Keys" FontWeight="SemiBold" Margin="0,20,0,4"/>
            <Grid x:Name="KeyGrid">
              <Grid.ColumnDefinitions><ColumnDefinition Width="150"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            </Grid>
            <TextBlock Text="If something goes wrong" FontWeight="SemiBold" Margin="0,20,0,4"/>
            <TextBlock TextWrapping="Wrap" Margin="0,0,0,4" Text="Downloads that used to work now fail: press Check for updates now, below. A newer yt-dlp is often the fix."/>
            <TextBlock TextWrapping="Wrap" Margin="0,0,0,4" Text="YouTube says to sign in to confirm you're not a bot: it has had too many requests from you. Leave it for a few hours."/>
            <TextBlock TextWrapping="Wrap" Margin="0,0,0,4" Text="SBS and iView only work in Australia, so turn off any VPN. BBC iPlayer needs a UK VPN and is only in menu.bat."/>
            <TextBlock TextWrapping="Wrap" Text="For anything else, the log at the bottom of the Queue tab shows what happened."/>
            <TextBlock Text="About" FontWeight="SemiBold" Margin="0,20,0,4"/>
            <TextBlock x:Name="VersionText" TextWrapping="Wrap" Margin="0,0,0,4" Text="Looks for newer versions once a day, when it opens."/>
            <TextBlock TextWrapping="Wrap" Margin="0,0,0,8" Foreground="#5A6068"
              Text="By phil2803. The SBS fix is by 0xvd. It uses yt-dlp, FFmpeg and Deno, which belong to their own makers. Free to use, share and change. Only download what you are entitled to watch."/>
            <WrapPanel>
              <Button x:Name="CheckButton" Content="Check for _updates now" Margin="0,0,8,8"/>
              <Button x:Name="GuideButton" Content="Full gui_de" Margin="0,0,8,8"/>
              <Button x:Name="ReportButton" Content="_Report a problem" Margin="0,0,8,8"/>
              <Button x:Name="CopyButton" Content="Copy _version details" Margin="0,0,8,8"/>
            </WrapPanel>
          </StackPanel>
        </ScrollViewer>
      </TabItem>
    </TabControl>
  </DockPanel>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$iconFile = Join-Path $scriptDir 'sbs_gui.ico'
if (Test-Path -LiteralPath $iconFile) { try { $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$iconFile, 'None', 'OnLoad') } catch { } }
$ui = @{}
foreach ($n in $xaml.SelectNodes("//*[@*[local-name()='Name' and namespace-uri()='http://schemas.microsoft.com/winfx/2006/xaml']]")) {
    $name = $n.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $ui[$name] = $window.FindName($name)
}

# ---------------------------------------------------------------- shared state
$newTable = New-Object Data.DataTable
foreach ($c in @(@('Tick', [bool]), @('Date', [datetime]), @('Title', [string]), @('Kind', [string]), @('Year', [string]), @('Note', [string]), @('Link', [string]), @('Site', [string]))) { [void]$newTable.Columns.Add($c[0], $c[1]) }
$pickTable = New-Object Data.DataTable
foreach ($c in @(@('Tick', [bool]), @('Title', [string]), @('Note', [string]), @('Link', [string]))) { [void]$pickTable.Columns.Add($c[0], $c[1]) }
# Pre = the comment / folder / DEST lines that sit above this link in the file.
$queueTable = New-Object Data.DataTable
foreach ($c in @(@('Link', [string]), @('Title', [string]), @('Status', [string]), @('Pct', [double]), @('Detail', [string]), @('Pre', [string]))) { [void]$queueTable.Columns.Add($c[0], $c[1]) }
[void]$queueTable.Columns.Add('Tick', [bool]); $queueTable.Columns['Tick'].DefaultValue = $false
$ui.NewGrid.ItemsSource   = $newTable.DefaultView
$ui.PickGrid.ItemsSource  = $pickTable.DefaultView
$ui.QueueGrid.ItemsSource = $queueTable.DefaultView

$queueTail  = ''                                   # lines after the last link
$queueStamp = $null                                # file time when last read or written
$names      = @{}                                  # link -> title
$have       = New-Object 'Collections.Generic.HashSet[string]'
$children   = New-Object Collections.ArrayList     # background scripts now running
$toExpand   = New-Object Collections.ArrayList     # links waiting for scrape_sbs.ps1
$expanding  = $null
$lister     = $null                                # the scrape_sbs.ps1 now running
$cancelled  = $false
$download   = $null                                # the download_sbs.ps1 now running
$running    = @{}                                 # links it was given
$current    = $null                                # link now downloading
$tried      = @{}                                 # links started since Start was pressed
$paused     = @{}                                 # site -> why it is left alone until the next Start
$stopping   = $false
$lastError  = ''
$lastFolder = ''
$secret     = ''
$refreshing = $false
$upcoming   = @{}                                 # link -> its row in What's new, if not available yet
$showingUp  = $false
$fetcher    = $null                                # the get_tools.ps1 now running
$afterTools = $null                                # what to do once it has finished
$updating   = $false                               # yt-dlp is being updated
$checking   = $false                               # looking for newer versions
$newer      = @{}                                  # yt-dlp / app -> the newer version that is out
$noDeno     = $false                               # the offer to get deno was turned down

# How far each unfinished download got, so the bar is right after a restart.
$progressFile = Join-Path $scriptDir 'sbs_gui_progress.txt'
$progress = @{}
$stream   = ''                                     # the file yt-dlp is on, e.g. x.f5299.mp4
$streams  = 0                                      # 1 = picture, 2 = sound
if (Test-Path -LiteralPath $progressFile) {
    foreach ($l in @(Read-Lines $progressFile)) { if ($l -match '^(\S+)\t(\d+)$') { $progress[$matches[1]] = [int]$matches[2] } }
}
function Save-Progress($link, [int]$pct) {
    if (-not $link -or [int]$progress[$link] -eq $pct) { return }
    if ($pct) { $progress[$link] = $pct } else { $progress.Remove($link) }
    try { [IO.File]::WriteAllLines($progressFile, [string[]]@($progress.Keys | ForEach-Object { "$_`t$($progress[$_])" })) } catch { }
}
# Where each finished item was saved, without the .mkv or .mp4: link -> D:\...\Title
$savedFile = Join-Path $scriptDir 'sbs_gui_files.txt'
$saved = @{}; $savedAs = ''
if (Test-Path -LiteralPath $savedFile) {
    foreach ($l in @(Read-Lines $savedFile)) { $k, $v = $l -split "`t", 2; if ($v) { $saved[$k] = $v } }
}
function Save-Place($link, $path) {
    if ($saved[$link] -eq $path) { return }
    $saved[$link] = $path
    try { [IO.File]::AppendAllText($savedFile, "$link`t$path`r`n", $utf8) } catch { }
}
function Get-StartText($link) { return "Available from $($upcoming[$link].Date.ToString('ddd d MMM, h:mm tt'))" }
# Status, bar and details for a link that is not downloading.
function Get-RestState($link) {
    if (Test-Have $link) { return 'Done', 100, 'Already downloaded' }
    if ($upcoming[$link]) { return 'Waiting', 0, (Get-StartText $link) }
    $n = [int]$progress[$link]
    if ($n) { return 'Waiting', $n, "$n% done, Start carries on from here" }
    return 'Waiting', 0, ''
}
$statusAt   = Get-Date                             # when the bottom line last changed
function Set-Status($text) { $ui.StatusText.Text = $text; $script:statusAt = Get-Date }
function Add-Log($text) {
    if ($ui.LogBox.LineCount -gt 3000) { $ui.LogBox.Clear() }
    $ui.LogBox.AppendText("$text`r`n")
    $ui.LogBox.ScrollToEnd()
}
function Update-Buttons {
    $ui.StartButton.IsEnabled   = -not $script:download -and -not $script:fetcher
    $ui.StopButton.IsEnabled    = [bool]$script:download
    $ui.RefreshButton.IsEnabled = -not $script:refreshing
    $ui.CheckButton.IsEnabled   = -not $script:checking -and -not $script:updating
    $ui.UpdateYtButton.IsEnabled = -not $script:fetcher
    $ui.CancelButton.Visibility = if ($script:expanding -or $script:fetcher) { 'Visible' } else { 'Collapsed' }
    $ui.BusyBar.Visibility = if ($children.Count) { 'Visible' } else { 'Hidden' }
    if (-not $script:refreshing) { $ui.BusyBar.IsIndeterminate = $true }
}

# ---------------------------------------------------------------- links
# The part of a link that downloaded.txt records, e.g. "sbs 2515996739912".
function Get-LinkId($url) {
    if ($url -match 'sbs\.com\.au/.*?/(\d+)$')                       { return "sbs $($matches[1])" }
    if ($url -match 'iview\.abc\.net\.au/.*?/?video/([A-Za-z0-9]+)$') { return "abciview $($matches[1])" }
    if ($url -match 'abc\.net\.au/listen/.*?/(\d+)$')                { return "abc $($matches[1])" }
    if ($url -match 'youtube\.com/(?:watch\?v=|shorts/|live/)([\w-]{11})') { return "youtube $($matches[1])" }
    return $null
}
function Test-Have($url) { $id = Get-LinkId $url; return [bool]($id -and $have.Contains($id)) }
function Read-Archive {
    if (-not (Test-Path -LiteralPath $archive)) { $have.Clear(); return }
    $lines = @(Read-Lines $archive)
    $have.Clear()
    foreach ($l in $lines) { [void]$have.Add($l.Trim()) }
}

# Works out what a link is: Kind = single (queue it), expand (list its episodes)
# or bad (Why says what is wrong).
function Get-LinkKind([string]$url) {
    $u = $url.Trim() -replace '^http://', 'https://'
    if ($u -notmatch '^https://') { $u = "https://$u" }
    $plain = ($u -replace '[?#].*$', '').TrimEnd('/')
    $kind = 'bad'; $why = "Not a site this window handles: $url"; $link = $plain
    $site = ''
    if ($u -match '^https://([^/]+)') { $site = $matches[1].ToLower() }
    if ($site -match '(^|\.)sbs\.com\.au$') {
        if ($plain -match '/\d{6,}$')             { $kind = 'single' }
        elseif ($plain -match '/ondemand/[^/]+/[^/]+') { $kind = 'expand' }
        else { $why = "Not an SBS show or film page: $url" }
    } elseif ($site -eq 'iview.abc.net.au') {
        if ($plain -match '/video/[A-Za-z0-9]+$') { $kind = 'single' }
        elseif ($plain -match '/show/[^/]+')      { $kind = 'expand' }
        else { $why = "Not an iView show page: $url" }
    } elseif ($site -match '(^|\.)abc\.net\.au$' -and $plain -match '/listen/programs/[^/]+') {
        if ($plain -match '/\d{6,}$') { $kind = 'single' } else { $kind = 'expand' }
    } elseif ($site -match '(^|\.)youtube\.com$') {
        # Only the video itself: with "&list=" left on, yt-dlp fetches the whole playlist.
        if ($u -match '[?&]v=([\w-]{11})')                    { $kind = 'single'; $link = "https://www.youtube.com/watch?v=$($matches[1])" }
        elseif ($plain -match '/(shorts|live)/[\w-]{11}$')    { $kind = 'single' }
        elseif ($u -match '/playlist\?(?:.*&)?list=([\w-]+)') { $kind = 'expand'; $link = "https://www.youtube.com/playlist?list=$($matches[1])" }
        elseif ($plain -match '/(@|channel/|c/|user/)[^/]+')  { $kind = 'expand' }
        else { $why = "Not a YouTube video, playlist or channel: $url" }
    } elseif ($site -eq 'youtu.be' -and $plain -match '/([\w-]{11})$') {
        $kind = 'single'; $link = "https://www.youtube.com/watch?v=$($matches[1])"
    } elseif ($site -match '(^|\.)bbc\.co\.uk$') { $why = "BBC needs the UK VPN, so use the menu for: $url" }
    return [pscustomobject]@{ Kind = $kind; Link = $link; Why = $why }
}

# A readable name: the title if known, otherwise made from the link.
function Get-LinkName($url) {
    if ($names[$url]) { return $names[$url] }
    $text = $null
    if ($url -match 'iview\.abc\.net\.au/show/([^/]+)/(?:series/([^/]+)/)?video/([^/]+)$') { $text = "$($matches[1]) series $($matches[2]) ($($matches[3]))" }
    elseif ($url -match '/(?:watch|video)/([^/]+)$')                        { return "Video $($matches[1])" }
    elseif ($url -match 'youtube\.com/(?:@|channel/|c/|user/)([^/]+)')       { return $matches[1] }
    elseif ($url -match 'youtube\.com/playlist')                            { return 'YouTube playlist' }
    elseif ($url -match '/show/([^/]+)/series/')                            { $text = $matches[1] }
    elseif ($url -match 'youtube\.com/.*?([\w-]{11})$')                     { return "YouTube video $($matches[1])" }
    elseif ($url -match '/([^/]+)/\d+$')                                    { $text = $matches[1] }
    elseif ($url -match '/([^/]+)$')                                        { $text = $matches[1] }
    if (-not $text) { return $url }
    return (Get-Culture).TextInfo.ToTitleCase($text.Replace('-', ' '))
}
function Save-Name($url, $title) {
    $title = "$title".Trim()
    if (-not $title -or $title -eq 'NA' -or $names[$url] -eq $title) { return }
    $names[$url] = $title
    try { [IO.File]::AppendAllText($namesFile, "$url`t$title`r`n", $utf8) } catch { }
}

# Pulls every link out of text, or out of something dropped on the window.
function Get-TextLinks([string]$text) {
    foreach ($m in [regex]::Matches($text, '(?i)(?:https?://|\bwww\.|\biview\.abc\.net\.au/|\byoutu\.be/)[^\s"''<>]+')) { $m.Value.TrimEnd('.', ',', ';', ')', ']') }
}
function Get-DroppedLinks($data) {
    $found = @()
    if ($data.GetDataPresent('UnicodeText')) { $found = @(Get-TextLinks ([string]$data.GetData('UnicodeText'))) }
    foreach ($f in 'UniformResourceLocatorW', 'text/x-moz-url') {
        if ($found.Count -or -not $data.GetDataPresent($f)) { continue }
        $raw = $data.GetData($f)
        if ($raw -is [IO.MemoryStream]) { $raw = [Text.Encoding]::Unicode.GetString($raw.ToArray()) }
        # Firefox adds the page title on a second line, so take only the first.
        $found = @(Get-TextLinks (("$raw" -split "[`0`r`n]")[0]))
    }
    if (-not $found.Count -and $data.GetDataPresent('FileDrop')) {
        foreach ($file in $data.GetData('FileDrop')) {
            if ($file -notlike '*.url') { continue }          # internet shortcuts only
            $line = [IO.File]::ReadAllLines($file) | Where-Object { $_ -match '^URL=' } | Select-Object -First 1
            if ($line) { $found += @(Get-TextLinks $line.Substring(4)) }
        }
    }
    return $found
}

# ---------------------------------------------------------------- queue file
function Test-IsLink($line) { $t = $line.Trim(); return ($t -match '^https?://') }
function Read-Queue {
    $lines = @()
    if (Test-Path -LiteralPath $queueFile) { $lines = @(Read-Lines $queueFile $ansi) }
    $old = @{}
    foreach ($r in $queueTable.Rows) { $old[$r.Link] = @($r.Status, $r.Pct, $r.Detail, $r.Tick) }
    $queueTable.Rows.Clear()
    $script:queueTail = ''; $script:queueStamp = $null
    if (-not (Test-Path -LiteralPath $queueFile)) { return }
    $script:queueStamp = (Get-Item -LiteralPath $queueFile).LastWriteTimeUtc
    $pre = @()
    foreach ($line in $lines) {
        if (-not (Test-IsLink $line)) { $pre += $line; continue }
        $link = $line.Trim()
        $s = $old[$link]
        if (-not $s) { $s = @(Get-RestState $link) }
        [void]$queueTable.Rows.Add($link, (Get-LinkName $link), $s[0], $s[1], $s[2], ($pre -join "`n"), [bool]$s[3])
        $pre = @()
    }
    $script:queueTail = $pre -join "`n"
    Update-QueueCount
}
function Get-QueueLines {
    foreach ($r in $queueTable.Rows) {
        if ($r.Pre) { $r.Pre -split "`n" }
        $r.Link
    }
    if ($queueTail) { $queueTail -split "`n" }
}
function Save-Queue {
    try {
        [IO.File]::WriteAllLines("$queueFile.new", [string[]]@(Get-QueueLines), $ansi)
        if (Test-Path -LiteralPath $queueFile) { [IO.File]::Replace("$queueFile.new", $queueFile, [NullString]::Value) }
        else { [IO.File]::Move("$queueFile.new", $queueFile) }
        $script:queueStamp = (Get-Item -LiteralPath $queueFile).LastWriteTimeUtc
    } catch { Set-Status "Could not save sbs_queue.txt: $($_.Exception.Message)" }
}
# Picks up changes made by the menu or a text editor while the window is open.
function Sync-Queue {
    $now = $null
    if (Test-Path -LiteralPath $queueFile) { $now = (Get-Item -LiteralPath $queueFile).LastWriteTimeUtc }
    if ($now -ne $script:queueStamp) { Read-Queue }
}
function Find-QueueRow($link) { foreach ($r in $queueTable.Rows) { if ($r.Link -eq $link) { return , $r } } }

# Adds links to the end of the queue; returns how many were new.
function Add-ToQueue($links) {
    Sync-Queue
    $known = @{}; foreach ($r in $queueTable.Rows) { $known[$r.Link] = $r }
    $added = 0
    foreach ($link in $links) {
        if ($known.ContainsKey($link)) { continue }
        $s = @(Get-RestState $link)
        $known[$link] = $queueTable.Rows.Add($link, (Get-LinkName $link), $s[0], $s[1], $s[2], $queueTail)
        $script:queueTail = ''
        $added++
    }
    if ($added) { Save-Queue }
    return $added
}
# Rows swap places but the comment and DEST lines stay where they are in the file.
function Move-Selected([int]$step) {
    Sync-Queue
    $i = $ui.QueueGrid.SelectedIndex; $j = $i + $step
    if ($i -lt 0 -or $j -lt 0 -or $j -ge $queueTable.Rows.Count) { return }
    $a = $queueTable.Rows[$i]; $b = $queueTable.Rows[$j]
    foreach ($c in 'Link', 'Title', 'Status', 'Pct', 'Detail', 'Tick') { $t = $a[$c]; $a[$c] = $b[$c]; $b[$c] = $t }
    Save-Queue
    $ui.QueueGrid.SelectedIndex = $j
    $ui.QueueGrid.ScrollIntoView($ui.QueueGrid.SelectedItem)
}
function Remove-QueueRows($links) {
    Sync-Queue
    $gone = 0
    foreach ($link in $links) {
        if ($running.ContainsKey($link)) { Set-Status 'That one is downloading now. Press Stop first.'; continue }
        for ($i = 0; $i -lt $queueTable.Rows.Count; $i++) {
            if ($queueTable.Rows[$i].Link -ne $link) { continue }
            $pre = $queueTable.Rows[$i].Pre
            if ($pre) {                              # keep the lines that sat above it
                if ($i + 1 -lt $queueTable.Rows.Count) {
                    $n = $queueTable.Rows[$i + 1]
                    $n.Pre = (@($pre, $n.Pre) | Where-Object { $_ }) -join "`n"
                } else { $script:queueTail = (@($pre, $queueTail) | Where-Object { $_ }) -join "`n" }
            }
            $queueTable.Rows.RemoveAt($i); $gone++
            $tried.Remove($link)                     # so adding it again tries it again
            break
        }
    }
    if ($gone) { Save-Queue; Update-QueueCount }
    return $gone
}

# ---------------------------------------------------------------- background scripts
# Runs one of the scripts hidden. The timer below passes each line it prints to
# $onLine, and its exit code to $onExit, so the window never has to wait.
function Start-Script([string]$script, [string[]]$options, [hashtable]$vars, [scriptblock]$onLine, [scriptblock]$onExit) {
    $p = New-Object Diagnostics.ProcessStartInfo
    $p.FileName = Join-Path $PSHOME 'powershell.exe'
    $p.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $scriptDir $script) + '" ' + ($options -join ' ')
    $p.WorkingDirectory = $scriptDir
    $p.UseShellExecute = $false; $p.CreateNoWindow = $true
    $p.RedirectStandardInput = $true; $p.RedirectStandardOutput = $true; $p.RedirectStandardError = $true
    $p.StandardOutputEncoding = $utf8; $p.StandardErrorEncoding = $utf8
    foreach ($k in $vars.Keys) { $p.EnvironmentVariables[$k] = [string]$vars[$k] }
    $proc = [Diagnostics.Process]::Start($p)
    $proc.StandardInput.Close()
    $child = @{ Proc = $proc; OnLine = $onLine; OnExit = $onExit
                Readers = @($proc.StandardOutput, $proc.StandardError)
                Reads = @($proc.StandardOutput.ReadLineAsync(), $proc.StandardError.ReadLineAsync()) }
    [void]$children.Add($child)
    Update-Buttons
    return $child
}
function Receive-Children {
    foreach ($c in @($children)) {
        for ($i = 0; $i -lt 2; $i++) {
            for ($n = 0; $n -lt 200 -and $c.Reads[$i] -and $c.Reads[$i].IsCompleted; $n++) {
                $line = $null
                if (-not $c.Reads[$i].IsFaulted) { $line = $c.Reads[$i].Result }
                if ($null -eq $line) { $c.Reads[$i] = $null; break }
                $c.Reads[$i] = $c.Readers[$i].ReadLineAsync()
                $line = $line.Trim([char]0xFEFF).TrimEnd()
                if ($line) { & $c.OnLine $line }
            }
        }
        if (-not $c.Reads[0] -and -not $c.Reads[1] -and $c.Proc.HasExited) {
            $children.Remove($c)
            $code = $c.Proc.ExitCode
            $c.Proc.Dispose()
            & $c.OnExit $code
            Update-Buttons
        }
    }
}
# Ends a script this window started, and whatever it started (yt-dlp, ffmpeg).
function Stop-Script($child) {
    if ($child -and -not $child.Proc.HasExited) {
        $k = Start-Process taskkill.exe -ArgumentList "/PID $($child.Proc.Id) /T /F" -WindowStyle Hidden -PassThru
        [void]$k.WaitForExit(5000)
    }
}

# ---------------------------------------------------------------- programs it needs
function Get-MissingTools {
    $f = Join-Path $scriptDir 'get_tools.ps1'
    if (Test-Path -LiteralPath $f) { & $f -List }
}
# Offers to fetch the programs if one of $need is missing. True means carry on
# now. If it is fetching them instead, $then runs when they are ready.
function Confirm-Tools([string[]]$need, [scriptblock]$then) {
    if ($script:updating) { Set-Status 'Still updating yt-dlp. Try again in a moment.'; return $false }
    if ($script:fetcher) {
        if ($then) { $script:afterTools = $then }
        Set-Status 'Still getting the programs. This carries on when they are ready.'
        return $false
    }
    $missing = @(Get-MissingTools)
    if (-not @($missing | Where-Object { $need -contains $_.Name }).Count) { return $true }
    $files = @($missing | ForEach-Object { $_.Files }) -join ', '
    $mb = ($missing | Measure-Object MB -Sum).Sum
    $a = [Windows.MessageBox]::Show($window, "Some programs the downloader needs are missing:`n$files`n`nDownload them now? It is about $mb MB. They come from their makers' own pages on GitHub, and each download is checked before it is used.", 'SBS downloader', 'YesNo', 'Question')
    if ($a -ne 'Yes') { Set-Status "Not downloaded: $files. Press Start downloading to be asked again."; return $false }
    $script:afterTools = $then
    Start-Fetch
    return $false
}
function Start-Fetch {
    $script:fetchSaid = ''; $script:fetchStopped = $false
    Set-Status 'Getting the programs...'
    $script:fetcher = Start-Script 'get_tools.ps1' @('-Yes') @{} {
        param($line)
        if ($line -match '^PROGRESS (\d+) (\d+)$') { if (-not $script:fetchStopped) { Set-Status "Getting the programs: $($matches[1]) of $($matches[2]) MB" }; return }
        Add-Log $line
        if ($line -match '^ERROR: (.+)$') { $script:fetchSaid = $matches[1] }
    } {
        param($code)
        $script:fetcher = $null
        $then = $script:afterTools; $script:afterTools = $null
        if ($script:fetchStopped) { Set-Status 'Stopped. Press Start downloading to be asked again.' }
        elseif ($code -ne 0) { Set-Status "Could not get all the programs. $($script:fetchSaid)" }
        else {
            Set-Status 'The programs are ready.'
            if ($then) { & $then }
        }
        if (Test-Path -LiteralPath (Join-Path $scriptDir 'yt-dlp.exe')) { Start-NextExpand } else { $toExpand.Clear() }
    }
    Update-Buttons
}
function Stop-Fetch {
    if (-not $script:fetcher) { return }
    $script:fetchStopped = $true
    Set-Status 'Stopping...'
    # Fetching runs nothing else, so it can be ended at once. An update runs yt-dlp.
    if ($script:updating) { Stop-Script $script:fetcher } else { try { $script:fetcher.Proc.Kill() } catch { } }
}

# ---------------------------------------------------------------- updates
# Looks for a newer yt-dlp and a newer version of this downloader. When the
# window opens it only says something if there is one.
function Start-UpdateCheck([switch]$Asked) {
    if ($script:checking -or $script:updating -or -not (Test-Path -LiteralPath (Join-Path $scriptDir 'get_tools.ps1'))) { return }
    $script:checking = $true; $script:checkAsked = [bool]$Asked; $script:checkSaid = ''; $script:here = @{}
    $newer.Clear()
    if ($Asked) { Set-Status 'Looking for newer versions...' }
    $options = @('-Check') + @(if ($Asked) { '-Now' })
    [void](Start-Script 'get_tools.ps1' $options @{} {
        param($line)
        if ($line -match '^HERE (\S+) (\S+)$') { $script:here[$matches[1]] = $matches[2] }
        elseif ($line -match '^NEWER (\S+) (\S+)$') { $newer[$matches[1]] = $matches[2] }
        elseif ($line -match '^ERROR: (.+)$') { $script:checkSaid = $matches[1] }
    } {
        param($code)
        $script:checking = $false
        Show-Updates
        if (-not $script:checkAsked) { return }
        if ($code -ne 0) { Set-Status "Could not look for newer versions. $($script:checkSaid)" }
        elseif ($newer.Count) { Set-Status 'See the blue bar at the top.' }
        else { Set-Status 'Everything is up to date.' }
    })
}
function Show-Updates {
    $y = $newer['yt-dlp']; $a = $newer['app']
    $ui.UpdateText.Text = @(
        if ($y) { "A newer yt-dlp is out ($y). Updating often fixes downloads that have stopped working." }
        if ($a) { "Version $a of this downloader is out." }) -join ' '
    $ui.UpdateYtButton.Visibility = if ($y) { 'Visible' } else { 'Collapsed' }
    $ui.UpdateAppButton.Visibility = if ($a) { 'Visible' } else { 'Collapsed' }
    $ui.UpdateBar.Visibility = if ($y -or $a) { 'Visible' } else { 'Collapsed' }
    $v = @(if ($script:here['app']) { "This is version $($script:here['app'])." }) + @(if ($script:here['yt-dlp']) { "yt-dlp is $($script:here['yt-dlp'])." })
    $ui.VersionText.Text = (@($v) + 'Looks for newer versions once a day, when it opens.') -join ' '
}
function Start-YtdlpUpdate {
    if ($script:download -or $script:expanding) { Set-Status 'yt-dlp is in use. Update it when the download has finished, or press Stop first.'; return }
    if ($script:fetcher) { return }
    $script:updating = $true; $script:fetchStopped = $false; $script:fetchSaid = ''; $script:nowAt = ''
    Set-Status 'Updating yt-dlp...'
    $script:fetcher = Start-Script 'get_tools.ps1' @('-UpdateYtdlp') @{} {
        param($line)
        Add-Log $line
        if ($line -match '^yt-dlp is now (\S+)\.$') { $script:nowAt = $matches[1] }
        if ($line -match 'ERROR: (.+)$' -and -not $script:fetchSaid) { $script:fetchSaid = $matches[1] }
    } {
        param($code)
        $script:fetcher = $null; $script:updating = $false
        if ($script:fetchStopped) { Set-Status 'Stopped. yt-dlp was not updated.' }
        elseif ($code -eq 0) { $script:here['yt-dlp'] = $script:nowAt; $newer.Remove('yt-dlp'); Show-Updates; Set-Status "yt-dlp is now $($script:nowAt)." }
        else { Set-Status "yt-dlp could not be updated. $($script:fetchSaid)" }
        Start-NextExpand
    }
    Update-Buttons
}

# ---------------------------------------------------------------- adding links
function Add-Links($links) {
    $links = @($links | Where-Object { $_ })
    if (-not $links.Count) { Set-Status 'No link found there.'; return }
    $single = @(); $bad = @(); $listing = 0
    foreach ($l in $links) {
        $k = Get-LinkKind $l
        if ($k.Kind -eq 'single') { $single += $k.Link }
        elseif ($k.Kind -eq 'expand') {
            if (-not $toExpand.Contains($k.Link) -and $script:expanding -ne $k.Link) { [void]$toExpand.Add($k.Link); $listing++ }
        } else { $bad += $k.Why }
    }
    $msg = @()
    if ($single.Count) {
        $single = @($single | Select-Object -Unique)
        $n = Add-ToQueue $single
        if ($n) { $msg += "Added $n to the queue." }
        if ($n -lt $single.Count) { $msg += "$($single.Count - $n) already in the queue." }
        if (-not $listing -and -not $script:expanding) { $ui.QueueTab.IsSelected = $true }
    }
    if ($listing) { $msg += 'Finding episodes...' }
    if ($bad.Count) { $msg += $bad[0]; if ($bad.Count -gt 1) { $msg += "(and $($bad.Count - 1) more)" } }
    if ($msg.Count) { Set-Status ($msg -join ' ') }
    # Later, not now: it may ask a question, and the browser would freeze if that
    # happened while a dragged link is being dropped.
    [void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Background, [Action]{ Start-NextExpand })
}
function Start-NextExpand {
    if ($script:expanding -or $script:updating -or -not $toExpand.Count) { return }
    if (-not (Test-Path -LiteralPath (Join-Path $scriptDir 'yt-dlp.exe')) -and -not (Confirm-Tools @('yt-dlp') $null)) {
        if (-not $script:fetcher) { $toExpand.Clear() }
        return
    }
    $script:expanding = $toExpand[0]; $toExpand.RemoveAt(0)
    $script:lastScrape = ''
    if (Test-Path -LiteralPath $pickFile) { Remove-Item -LiteralPath $pickFile }
    Set-Status "Finding episodes: $(Get-LinkName $script:expanding)..."
    $script:lister = Start-Script 'scrape_sbs.ps1' @('-Url', "`"$script:expanding`"", '-OutFile', "`"$pickFile`"") @{} { param($line) Add-Log $line; if ($line -match 'ERROR|could not|No episodes|Unrecognised|lists other') { $script:lastScrape = $line.Trim() } } {
        param($code)
        $from = $script:expanding; $script:expanding = $null
        if ($script:cancelled) { $script:cancelled = $false; Set-Status 'Cancelled.'; Start-NextExpand; return }
        $rows = @()
        if (Test-Path -LiteralPath $pickFile) { $rows = @([IO.File]::ReadAllLines($pickFile, $utf8) | Where-Object { $_ }); Remove-Item -LiteralPath $pickFile }
        $known = @{}; foreach ($r in $pickTable.Rows) { $known[$r.Link] = $true }
        $links = @()
        foreach ($row in $rows) {
            $link, $title = $row -split "`t", 2
            # A channel that could not be listed comes back as itself; never queue that.
            if ($known[$link] -or (Get-LinkKind $link).Kind -ne 'single') { continue }
            $known[$link] = $true; $links += $link
            Save-Name $link $title
        }
        if ($links.Count -eq 1 -and $pickTable.Rows.Count -eq 0) {
            $n = Add-ToQueue $links
            $ui.QueueTab.IsSelected = $true
            Set-Status $(if ($n) { "Added: $(Get-LinkName $links[0])" } else { 'Already in the queue.' })
        } elseif ($links.Count) {
            foreach ($l in $links) {
                $note = if (Test-Have $l) { 'Already downloaded' } elseif (Find-QueueRow $l) { 'In the queue' } else { '' }
                [void]$pickTable.Rows.Add($false, (Get-LinkName $l), $note, $l)
            }
            $ui.PickTab.Visibility = 'Visible'; $ui.PickTab.IsSelected = $true
            Update-PickCount
            Set-Status "Found $($links.Count) in $(Get-LinkName $from). Tick the ones you want."
        } elseif ($rows.Count -and $rows[0] -match '^https://www\.youtube\.com/') {
            Set-Status "YouTube did not give a list of videos for $(Get-LinkName $from). Try again later."
        } else {
            Set-Status "Nothing found for $(Get-LinkName $from). $($script:lastScrape)"
        }
        Start-NextExpand
    }
    Update-Buttons
}
function Stop-Listing {
    if (-not $script:expanding) { return }
    $toExpand.Clear(); $script:cancelled = $true
    Set-Status 'Stopping...'
    Stop-Script $script:lister
}
function Get-Ticked($table) { foreach ($r in $table.Rows) { if ($r.Tick) { $r.Link } } }
function Update-PickCount { $ui.PickCount.Text = "$(@(Get-Ticked $pickTable).Count) of $($pickTable.Rows.Count) ticked" }
function Update-QueueCount {
    $n = @(Get-Ticked $queueTable).Count
    $ui.RemoveButton.Content = if ($n) { "Remove $n ticked (Del)" } else { 'Remove selected (Del)' }
}
function Close-Pick { $pickTable.Rows.Clear(); $ui.PickTab.Visibility = 'Collapsed' }

# ---------------------------------------------------------------- downloading
function Get-Login {
    if (-not (Test-Path -LiteralPath $loginFile)) { return $null }
    try { return (Import-Clixml -LiteralPath $loginFile).GetNetworkCredential() } catch { return $null }
}
# True if a login was typed into download_sbs.ps1, as the menu uses.
function Test-ScriptLogin {
    $t = [IO.File]::ReadAllText((Join-Path $scriptDir 'download_sbs.ps1'))
    return ($t -match '(?m)^\s*\$sbsUser\s*=\s*["''](?!YOUR_)[^"'']+["'']')
}
function Set-Row($link, $values) {
    foreach ($r in $queueTable.Rows) {                # the same link can be in the file twice
        if ($r.Link -eq $link) { foreach ($k in $values.Keys) { $r[$k] = $values[$k] } }
    }
}
# The queue is downloaded one item at a time, each by its own run of
# download_sbs.ps1, so items can be added, moved and removed while it works.
# (ABC Listen goes in batches: the script may fetch those several at a time.)
function Get-Site($link) { if ($link -match 'youtube\.com|youtu\.be') { 'youtube' } elseif ($link -match 'sbs\.com\.au') { 'sbs' } else { '' } }
function Test-Ready($r) { return ($r.Status -eq 'Waiting' -and -not $upcoming[$r.Link] -and -not $tried[$r.Link] -and -not $paused[(Get-Site $r.Link)]) }

# What to download next, and the queue lines to give the script: the folder
# lines above it, the DEST in force there, then the link.
function Get-NextItems {
    $folders = @(); $dest = @(); $pick = @(); $pickDest = ''
    foreach ($r in $queueTable.Rows) {
        foreach ($l in ($r.Pre -split "`n")) {
            $l = $l.Trim()
            if ($l -match '^DEST[=:]') { $dest = @($l) }
            elseif ($l -match '^\w+\s*=') { if ($pick.Count) { return @{ Links = $pick; Lines = $folders + $pickDest + $pick } }; $folders += $l }
        }
        if (-not (Test-Ready $r)) { continue }
        $listen = $r.Link -match 'abc\.net\.au/listen/'
        if (-not $pick.Count) {
            $pick = @($r.Link); $pickDest = $dest
            if (-not $listen) { break }
        } elseif ($listen -and "$dest" -eq "$pickDest" -and $pick -notcontains $r.Link) { $pick += $r.Link }
    }
    if ($pick.Count) { return @{ Links = $pick; Lines = $folders + $pickDest + $pick } }
}

function Update-Have { try { Read-Archive } catch { Add-Log "Could not read downloaded.txt: $($_.Exception.Message)" } }
# Records how an item went. yt-dlp can hit an error and still report success, or
# be stopped just after finishing, so downloaded.txt has the last word.
function Complete-Item($link, [string]$status, [string]$why, [switch]$NoRead) {
    if (-not $running[$link] -or $running[$link] -eq 'settled') { return }
    $running[$link] = 'settled'
    if (-not $NoRead) { Update-Have }
    $id = Get-LinkId $link
    if ($id) { if ($have.Contains($id)) { $status = 'Done' } elseif ($status -eq 'Done') { $status = 'Failed' } }
    elseif ($status -eq 'Done' -and $script:lastError) { $status = 'Failed' }
    if ($status -eq 'Done') {
        Set-Row $link @{ Status = 'Done'; Pct = 100; Detail = '' }
        if ($link -eq $script:current -and $script:savedAs) { Save-Place $link $script:savedAs }
        Save-Progress $link 0
    } elseif ($status -eq 'Stopped') {
        $n = [int]$progress[$link]
        Set-Row $link @{ Status = 'Stopped'; Detail = "$(if ($n) { "$n% done, " })Start carries on from here" }
    } else {
        if (-not $why) { $why = if ($script:lastError) { $script:lastError } else { 'Did not finish' } }
        Set-Row $link @{ Status = 'Failed'; Detail = $why }
        # Trying the rest of that site now would only be refused again.
        $site = Get-Site $link
        if ($site -eq 'youtube' -and $why -match 'not a bot') { $paused[$site] = 'YouTube is refusing downloads for now. Wait an hour or so, then press Start.' }
        elseif ($site -eq 'sbs' -and $why -match 'Invalid username/password') { $paused[$site] = 'SBS did not accept the login. Check it in Settings, then press Start.' }
        if ($paused[$site]) {
            foreach ($r in $queueTable.Rows) { if ($r.Status -eq 'Waiting' -and (Get-Site $r.Link) -eq $site) { $r.Detail = $paused[$site] } }
        }
    }
}

function Start-Download {
    if ($script:download) { return }
    Sync-Queue
    Update-Upcoming
    if (-not (Confirm-Tools @('yt-dlp', 'ffmpeg') { Start-Download })) { return }
    if (-not (Test-Path -LiteralPath (Join-Path $scriptDir 'yt-dlp.exe'))) { Set-Status "yt-dlp.exe is not in $scriptDir. The README says where to get it."; return }
    $sbs = $false; $any = $false; $later = $false; $youtube = $false
    foreach ($r in $queueTable.Rows) {
        if ($r.Status -notin 'Waiting', 'Failed', 'Stopped') { continue }
        if ($upcoming[$r.Link]) { $r.Detail = Get-StartText $r.Link; $later = $true; continue }
        $any = $true
        if ((Get-Site $r.Link) -eq 'sbs') { $sbs = $true }
        if ((Get-Site $r.Link) -eq 'youtube') { $youtube = $true }
    }
    if (-not $any) { Set-Status $(if ($later) { 'Nothing to download yet. Details shows when each one is available.' } else { 'Nothing is waiting in the queue.' }); return }
    if ($sbs -and -not (Get-Login) -and -not (Test-ScriptLogin)) {
        $ui.SettingsTab.IsSelected = $true
        Set-Status 'SBS needs a free On Demand login. Fill it in here, press Save login, then Start again.'
        return
    }
    if ($youtube -and -not $script:noDeno -and -not (Confirm-Tools @('deno') { Start-Download })) {
        if ($script:fetcher) { return }
        $script:noDeno = $true                         # YouTube can sometimes manage without it
    }
    foreach ($r in $queueTable.Rows) {
        if ($r.Status -in 'Waiting', 'Failed', 'Stopped' -and -not $upcoming[$r.Link]) { $r.Status = 'Waiting'; $r.Pct = [int]$progress[$r.Link]; $r.Detail = '' }
    }
    $tried.Clear(); $paused.Clear(); $script:stopping = $false
    Start-NextDownload
}
# Starts the next waiting item, or says how it all went.
function Start-NextDownload {
    try { Sync-Queue } catch { Add-Log "Could not read sbs_queue.txt: $($_.Exception.Message)" }
    Update-Upcoming
    $next = Get-NextItems
    if (-not $next) {
        $f = @($queueTable.Rows | Where-Object { $tried[$_.Link] -and $_.Status -eq 'Failed' }).Count
        $later = @($queueTable.Rows | Where-Object { $_.Status -eq 'Waiting' -and $upcoming[$_.Link] }).Count
        $say = @(if ($f) { "Finished, but $f failed. Press Start to try again." } elseif (-not $paused.Count) { 'All downloads finished.' }) + @($paused.Values) + @(if ($later) { "$later not available yet." })
        Set-Status ($say -join ' ')
        return
    }
    foreach ($l in $next.Links) { $tried[$l] = $true; $running[$l] = 'waiting' }
    $script:current = if ($next.Links.Count -eq 1) { $next.Links[0] }
    $script:lastError = ''; $script:streams = 0; $script:stream = ''
    $vars = @{}
    if ((Get-Site $next.Links[0]) -eq 'sbs') {
        $login = Get-Login
        if ($login) {
            $vars = @{ SBS_GUI_USER = $login.UserName; SBS_GUI_PASS = $login.Password }
            $script:secret = $login.Password
        }
    }
    if ($script:current) { Show-Current $script:current }
    try {
        [IO.File]::WriteAllLines($runFile, [string[]]$next.Lines, $ansi)
        $script:download = Start-Script 'download_sbs.ps1' @('-Queue', "`"$runFile`"", '-NoPause') $vars ${function:Read-DownloadLine} ${function:Complete-Download}
    } catch {
        foreach ($l in $next.Links) { Set-Row $l @{ Status = 'Failed'; Detail = 'The downloader could not be started' } }
        $running.Clear(); $script:current = $null
        Set-Status "The downloader could not be started: $($_.Exception.Message)"
    }
}
function Show-Current($link) {
    $script:savedAs = ''
    $script:current = $link; $script:lastError = ''; $script:streams = 0; $script:stream = ''
    Set-Row $link @{ Status = 'Downloading'; Pct = [int]$progress[$link]; Detail = 'Starting...' }
    $left = @($queueTable.Rows | Where-Object { (Test-Ready $_) -or ($_.Link -ne $link -and $running[$_.Link] -eq 'waiting') }).Count
    Set-Status "Downloading: $(Get-LinkName $link)$(if ($left) { " ($left more waiting)" })"
}
function Read-DownloadLine($line) {
    if ($script:secret) { $line = $line.Replace($script:secret, '********') }
    if ($line -match '^\[download\]\s+([\d.]+)%\s*(.*)$') {
        # yt-dlp reports the video, then the sound, then finishes up.
        $pct = [double]::Parse($matches[1], [Globalization.CultureInfo]::InvariantCulture)
        $more = $matches[2] -replace '\(frag.*$', '' -replace '~\s*', '' -replace '\s+', ' '
        if (-not $script:streams) { return }          # only the subtitles
        $what = ''
        if ($script:streams -gt 1) { $what = 'Sound: '; $bar = 99 }      # small, so the bar stays put
        else { $bar = [Math]::Min($pct, 99) }
        Set-Row $script:current @{ Pct = $bar; Detail = "$what$pct% $more".Trim() }
        Save-Progress $script:current ([Math]::Floor($bar))
        return
    }
    Add-Log $line
    # Counts the picture and sound files; subtitles are not counted.
    if ($line -match '^\[download\] (?:Destination: (.+)|(.+) has already been downloaded)$') {
        $path = "$($matches[1])$($matches[2])"; $file = Split-Path -Leaf $path
        if ($file -notmatch '\.(vtt|srt|ttml|ass|dfxp)$') { $script:savedAs = $path -replace '\.[A-Za-z0-9]{2,4}$', '' -replace '\.f[\w-]+$', '' }
        if ($file -match '\.(vtt|srt|ttml|ass|dfxp)$') { $script:streams = 0; $script:stream = '' }
        elseif ($file -ne $script:stream) { $script:stream = $file; $script:streams++ }
    } elseif ($line -match '^Retry ') { $script:streams = 0; $script:stream = '' }
    if ($line -match '^Downloading: (.+)$') {
        $link = $matches[1]
        if ($script:current -ne $link) {              # the next one of a batch
            if ($script:current) { Complete-Item $script:current 'Done' }
            Show-Current $link
        }
    } elseif ($line -match '^\s+-> (.+)$') { $script:lastFolder = $matches[1] }
    elseif ($line -match '^ABC Listen: \d+ episode') {
        foreach ($r in $queueTable.Rows) {
            if ($running[$r.Link] -eq 'waiting') { $r.Status = 'Downloading'; $r.Detail = 'Several at once, no percentage' }
        }
        Set-Status $line
    }
    elseif ($line -match '^\[\d+/\d+\] NO AUDIO (\S+)') { Complete-Item $matches[1] 'Failed' 'This page has no audio' }
    elseif ($line -match '^\[\d+/\d+\] FAILED\s+(\S+)\s*(.*)$') { Complete-Item $matches[1] 'Failed' $matches[2] }
    elseif ($line -match '^\[(\d+/\d+)\] OK') { Set-Status "ABC Listen: $($matches[1]) fetched" }
    elseif ($line -match '^Skipping \(no audio.*?\): (.+)$') { Complete-Item $matches[1] 'Failed' 'This page has no audio' }
    elseif ($line -match '^Skipping \(.*?\): (.+)$') { $l = $matches[1]; Complete-Item $l 'Done'; Set-Row $l @{ Detail = 'Already downloaded' } }
    elseif ($line -match 'has already been recorded in the archive') { Complete-Item $script:current 'Done'; Set-Row $script:current @{ Detail = 'Already downloaded' } }
    # "FAILED after 3 attempts" is left to Complete-Item: the reason can arrive just after it.
    elseif ($line -match '^Retry ') { Set-Row $script:current @{ Detail = $line } }
    elseif ($line -match '^ERROR: (.+)$') { $script:lastError = $matches[1] }
    elseif ($line -match '^\[(Merger|VideoRemuxer|SubtitlesConvertor|FixupM3u8)\]') { Set-Row $script:current @{ Detail = 'Finishing...' } }
    elseif ($line -match '^\[download\] Destination: (.+)$') {
        $stem = Split-Path -Leaf $matches[1]
        $stem = $stem -replace '\.[A-Za-z0-9]{2,4}$', '' -replace '\.(f[\w-]+|en)$', ''
        if ($stem -and $script:current -and -not $names[$script:current]) {
            Save-Name $script:current $stem
            Set-Row $script:current @{ Title = $stem }
        }
    }
}
function Complete-Download($code) {
    $script:download = $null; $script:secret = ''
    if (Test-Path -LiteralPath $runFile) { Remove-Item -LiteralPath $runFile -ErrorAction SilentlyContinue }
    $status = if ($script:stopping) { 'Stopped' } elseif ($code -ne 0) { 'Failed' } else { 'Done' }
    Update-Have
    foreach ($l in @($running.Keys)) { Complete-Item $l $status -NoRead }
    $running.Clear(); $script:current = $null
    if ($script:stopping) { Set-Status 'Stopped. Press Start to carry on.' } else { Start-NextDownload }
}

# ---------------------------------------------------------------- what's new
function Update-NewFilter {
    $parts = @()
    $find = $ui.FindBox.Text.Trim()
    if ($find) {
        $safe = [regex]::Replace($find, '[\[\]%*]', { param($m) "[$($m.Value)]" }).Replace("'", "''")
        $parts += "Title LIKE '%$safe%'"
    }
    $days = [int]$ui.PeriodBox.SelectedItem.Tag
    $up = $days -lt 0
    $now = (Get-Date).ToString('MM/dd/yyyy HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    $parts += "Date $(if ($up) { '>' } else { '<=' }) #$now#"
    $site = [string]$ui.SiteBox.SelectedItem.Tag
    if ($site) { $parts += "Site = '$site'" }
    $ui.OlderBox.IsEnabled = -not $up -and $site -ne 'iView'
    if ($up -ne $script:showingUp) {                  # soonest first, or newest first
        $script:showingUp = $up
        foreach ($c in $ui.NewGrid.Columns) { $c.SortDirection = $null }
        $ui.NewGrid.Items.SortDescriptions.Clear()
        $newTable.DefaultView.Sort = if ($up) { 'Date ASC, Title ASC' } else { 'Date DESC, Title ASC' }
    }
    if ($days -gt 0) {
        $since = (Get-Date).Date.AddDays(-$days).ToString('MM/dd/yyyy HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        $p = "Date >= #$since#"
        if ($ui.OlderBox.IsChecked -and $site -ne 'iView') { $p = "($p OR (Note = 'Recently added' AND Kind = 'Series'))" }
        $parts += $p
    }
    $newTable.DefaultView.RowFilter = $parts -join ' AND '
    Update-NewCount
}
# Titles that have become available since the list was read.
function Update-Upcoming {
    $now = Get-Date; $started = $false
    foreach ($l in @($upcoming.Keys)) {
        if ($upcoming[$l].Date -gt $now) { continue }
        $upcoming[$l].Note = ''; $upcoming.Remove($l); $started = $true
        Set-Row $l @{ Detail = '' }
    }
    if ($started) { Update-NewFilter }
}
function Update-NewCount {
    $site = [string]$ui.SiteBox.SelectedItem.Tag; $when = @(); $none = @()
    foreach ($c in @(@('SBS', $cacheFile), @('iView', $iviewFile))) {
        if ($site -and $site -ne $c[0]) { continue }
        if ($damaged[$c[0]]) { $when += "the saved $($c[0]) list is damaged, press Refresh" }
        elseif (Test-Path -LiteralPath $c[1]) { $when += "$($c[0]) read $((Get-Item -LiteralPath $c[1]).LastWriteTime.ToString('d MMM h:mm tt'))" }
        else { $none += $c[0] }
    }
    if (-not $when.Count) { $ui.NewCount.Text = 'No list yet. Press Refresh; it takes a few minutes the first time.'; return }
    if ($none.Count) { $when += "$($none -join ' and ') not read yet, press Refresh" }
    $ui.NewCount.Text = "$($newTable.DefaultView.Count) $(if ($script:showingUp) { 'coming up' } else { 'shown' }), $(@(Get-Ticked $newTable).Count) ticked. $($when -join '; ')"
    $ui.NewCount.Text = $ui.NewCount.Text -replace '\. the saved', '. The saved'
}
$damaged = @{}                                     # site -> $true if its saved list can't be read
function Read-NewTitles {
    $now = Get-Date
    $ticked = @{}; foreach ($l in @(Get-Ticked $newTable)) { $ticked[$l] = $true }
    $newTable.BeginLoadData()
    $newTable.Rows.Clear(); $upcoming.Clear(); $damaged.Clear()
    foreach ($c in @(@('SBS', $cacheFile), @('iView', $iviewFile))) {
        if (-not (Test-Path -LiteralPath $c[1])) { continue }
        try { $items = @([IO.File]::ReadAllText($c[1]) | ConvertFrom-Json | ForEach-Object { $_ }) }
        catch { $damaged[$c[0]] = $true; continue }
        foreach ($t in $items) {
            $start = $t.Start
            if ($start -isnot [datetime]) { $start = [datetime]::Parse($start, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
            $start = $start.ToLocalTime()
            $soon = $start -gt $now                   # listed, but not available yet
            $note = if ($soon) { "Starts $($start.ToString('h:mm tt'))" } elseif ($t.Note) { $t.Note } elseif ($t.Recent) { 'Recently added' } else { '' }
            $row = $newTable.Rows.Add([bool]$ticked[$t.Link], $start, $t.Title, $t.Kind, "$($t.Year)", $note, $t.Link, $c[0])
            if ($soon) { $upcoming[$t.Link] = $row }
        }
    }
    $newTable.EndLoadData()
    Update-NewFilter
}
# One read is about 600 requests, and SBS blocks an address that sends too many.
function Confirm-Refresh($when) {
    $a = [Windows.MessageBox]::Show($window, "The list was read from SBS at $($when.ToString('h:mm tt')).`n`nReading it again sends SBS about 600 requests, and it can block you for a few hours if that happens too often. Read it again now?", 'SBS downloader', 'YesNo', 'Question', 'No')
    return ($a -eq 'Yes')
}
# list_sbs.ps1 and list_iview.ps1 print "PROGRESS round done total" as they go.
function Show-Refresh([string]$site, [int]$round, [int]$done, [int]$total) {
    $ui.BusyBar.IsIndeterminate = $false
    $ui.BusyBar.Value = 100 * $done / [Math]::Max($total, 1)
    # Leave a download's line alone, and give any other message time to be read.
    if ($script:download) { return }
    if ($ui.StatusText.Text -notlike 'Reading *' -and ((Get-Date) - $script:statusAt).TotalSeconds -lt 6) { return }
    if ($site -eq 'SBS') { Set-Status "Reading SBS collections, round $round of 3: $done of $total" }
    elseif ($round -lt 3) { Set-Status "Reading iView's lists: $done of $total" }
    else { Set-Status "Reading iView's dates: $done of $total" }
}
# Reads the site chosen in the list. iView goes first because it is quick after the
# first time. With both chosen, an SBS list under 3 hours old is left as it is.
function Start-Refresh {
    if ($script:refreshing) { return }
    $site = [string]$ui.SiteBox.SelectedItem.Tag
    $todo = @(if ($site -ne 'SBS') { 'iView' }); $script:refreshDid = @()
    if ($site -ne 'iView') {
        $when = if (-not $damaged['SBS'] -and (Test-Path -LiteralPath $cacheFile)) { (Get-Item -LiteralPath $cacheFile).LastWriteTime }
        $fresh = $when -and ((Get-Date) - $when).TotalHours -lt 3
        if ($fresh -and $site) { if (Confirm-Refresh $when) { $todo += 'SBS' } }
        elseif ($fresh) { $script:refreshDid = @("SBS was read at $($when.ToString('h:mm tt')), so it was left alone; choose SBS under Site to read it again.") }
        else { $todo += 'SBS' }
    }
    if (-not $todo.Count) { return }
    $script:refreshing = $true; $script:refreshTodo = $todo
    Start-NextRefresh
}
function Start-NextRefresh {
    if (-not $script:refreshTodo.Count) {
        $script:refreshing = $false
        Update-Buttons
        Set-Status ($script:refreshDid -join ' ')
        return
    }
    $script:refreshSite = $script:refreshTodo[0]; $script:refreshTodo = @($script:refreshTodo | Select-Object -Skip 1)
    $script:refreshSaid = @(); $script:refreshFrom = Get-Date
    $ui.BusyBar.IsIndeterminate = $true
    if (-not $script:download) { Set-Status "Reading $($script:refreshSite)..." }
    $run = if ($script:refreshSite -eq 'SBS') { 'list_sbs.ps1', @('-Days', '0', '-NoOpen', '-Refresh', '-CacheOnly') } else { 'list_iview.ps1', @() }
    try {
        [void](Start-Script $run[0] $run[1] @{} {
            param($line)
            if ($line -match '^PROGRESS (\d+) (\d+) (\d+)$') { Show-Refresh $script:refreshSite $matches[1] $matches[2] $matches[3]; return }
            Add-Log $line; $script:refreshSaid += $line
        } { param($code) Complete-Refresh $code })
    } catch { Complete-Refresh 1 }
}
function Complete-Refresh($code) {
    $site = $script:refreshSite; $file = if ($site -eq 'SBS') { $cacheFile } else { $iviewFile }
    if ($code -eq 0 -and (Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file).LastWriteTime -ge $script:refreshFrom.AddSeconds(-2)) {
        Read-NewTitles
        $n = @($newTable.Rows | Where-Object { $_.Site -eq $site }).Count
        $up = @($newTable.Rows | Where-Object { $_.Site -eq $site -and $upcoming[$_.Link] }).Count
        $script:refreshDid += "Read $($n - $up) titles from $site$(if ($up) { ", and $up coming up" })."
    } elseif ($script:refreshSaid -match 'refusing requests') {
        $script:refreshDid += "$site is refusing requests for now, usually because too many were sent. Try again in a few hours. The old list is kept."
    } else { $script:refreshDid += "$site could not be read completely, so the old list is kept. The log on the Queue tab has the details." }
    Start-NextRefresh
}

# ---------------------------------------------------------------- settings
# Folders live in sbs_queue.txt as "sbstv = D:\...", the same as for the menu.
# The defaults are the same as in download_sbs.ps1: D: if the PC has one, otherwise the user's own Videos and Music folders.
$drive = New-Object IO.DriveInfo 'D'
if ($drive.IsReady -and $drive.DriveType -ne 'CDRom') { $videoRoot = 'D:\video'; $audioRoot = 'D:\audio' }
else { $videoRoot = [Environment]::GetFolderPath('MyVideos'); $audioRoot = [Environment]::GetFolderPath('MyMusic') }
$folderKeys = @(@('sbstv', 'SBS series', "$videoRoot\sbs\tv"), @('sbsmovies', 'SBS films', "$videoRoot\sbs\movies"), @('iview', 'iView', "$videoRoot\iview"),
                @('youtube', 'YouTube', "$videoRoot\youtube"), @('abclisten', 'ABC Listen', "$audioRoot\abc listen"))
$folderBoxes = @{}
foreach ($f in $folderKeys) {
    $row = $ui.FolderGrid.RowDefinitions.Count
    $ui.FolderGrid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition))
    $label = New-Object Windows.Controls.Label; $label.Content = $f[1]; $label.Padding = '0,5'
    $box = New-Object Windows.Controls.TextBox; $box.Margin = '0,0,0,8'
    [Windows.Automation.AutomationProperties]::SetName($box, $f[1])
    $btn = New-Object Windows.Controls.Button; $btn.Content = 'Browse...'; $btn.Margin = '8,0,0,8'; $btn.Tag = $f[0]
    [Windows.Automation.AutomationProperties]::SetName($btn, "Browse for $($f[1])")
    $btn.Add_Click({
        $b = $folderBoxes[$this.Tag]
        $d = New-Object Windows.Forms.FolderBrowserDialog
        $d.SelectedPath = $b.Text
        if ($d.ShowDialog() -eq 'OK') { $b.Text = $d.SelectedPath }
    })
    $col = 0
    foreach ($c in $label, $box, $btn) {
        [Windows.Controls.Grid]::SetRow($c, $row); [Windows.Controls.Grid]::SetColumn($c, $col); $col++
        [void]$ui.FolderGrid.Children.Add($c)
    }
    $folderBoxes[$f[0]] = $box
}
function Read-Settings {
    $lines = @()
    if (Test-Path -LiteralPath $queueFile) { $lines = @(Read-Lines $queueFile $ansi) }
    foreach ($f in $folderKeys) {
        $folderBoxes[$f[0]].Text = $f[2]
        foreach ($l in $lines) { if ($l -match "^\s*$($f[0])\s*=\s*(.+)$") { $folderBoxes[$f[0]].Text = $matches[1].Trim() } }
    }
    $login = Get-Login
    if ($login) { $ui.UserBox.Text = $login.UserName; $ui.LoginText.Text = 'A login is saved, encrypted by Windows for this user on this PC. To change it, fill in both boxes.' }
    elseif (Test-ScriptLogin) { $ui.LoginText.Text = 'Using the login in download_sbs.ps1. If you fill this in, the window uses this one instead, kept encrypted by Windows.' }
    else { $ui.LoginText.Text = 'SBS needs a free On Demand account. The login is kept encrypted by Windows for this user on this PC.' }
}
function Save-Folders {
    foreach ($f in $folderKeys) {
        $v = $folderBoxes[$f[0]].Text.Trim().TrimEnd('\')
        if ($v -notmatch '^[A-Za-z]:\\[^*?"|<>:]+$') { Set-Status "$($f[1]): type a full folder such as D:\video"; return }
        if (-not (Test-Path -LiteralPath $v.Substring(0, 3))) { Set-Status "$($f[1]): there is no $($v.Substring(0, 2)) drive."; return }
    }
    Sync-Queue
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($l in @(Get-QueueLines)) { $lines.Add($l) }
    $top = 0
    foreach ($f in $folderKeys) {
        $new = "$($f[0]) = $($folderBoxes[$f[0]].Text.Trim().TrimEnd('\'))"; $hit = $false
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match "^\s*$($f[0])\s*=") { $lines[$i] = $new; $hit = $true } }
        if (-not $hit) { $lines.Insert($top, $new); $top++ }
    }
    try { [IO.File]::WriteAllLines($queueFile, $lines, $ansi) } catch { Set-Status "Could not save: $($_.Exception.Message)"; return }
    Read-Queue
    Set-Status 'Folders saved. They apply from the next item to download.'
}
function Save-Login {
    $u = $ui.UserBox.Text.Trim()
    if (-not $u -or -not $ui.PassBox.Password) { Set-Status 'Fill in both the email and the password.'; return }
    New-Object Management.Automation.PSCredential($u, $ui.PassBox.SecurePassword) | Export-Clixml -LiteralPath $loginFile
    $ui.PassBox.Clear()
    Read-Settings
    Set-Status 'Login saved.'
}

# ---------------------------------------------------------------- buttons, keys, drops
function Add-FromClipboard {
    $t = ''
    try { $t = [Windows.Clipboard]::GetText() } catch { }
    Add-Links @(Get-TextLinks $t)
}
function Add-FromBox {
    if (-not $ui.LinkBox.Text.Trim()) { Set-Status 'Type or paste a link first.'; return }
    $l = @(Get-TextLinks $ui.LinkBox.Text)
    if (-not $l.Count) { $l = @($ui.LinkBox.Text) }
    $ui.LinkBox.Clear()
    Add-Links $l
}
$ui.AddButton.Add_Click({ Add-FromBox })
$ui.CancelButton.Add_Click({ if ($script:expanding) { Stop-Listing } else { Stop-Fetch } })
$ui.PasteButton.Add_Click({ Add-FromClipboard })
$ui.UpdateYtButton.Add_Click({ Start-YtdlpUpdate })
$ui.UpdateAppButton.Add_Click({ Start-Process 'https://github.com/phil2803/yt-dlp-sbsfix/releases/latest' })
$ui.CheckButton.Add_Click({ Start-UpdateCheck -Asked })

# ---------------------------------------------------------------- help
foreach ($k in @(@('F1', 'This page'), @('F5', "Read What's new again"), @('Ctrl+V', 'Add the link you copied'), @('Ins or Space', 'Tick or untick the selected rows'),
                 @('Shift+click', 'Select a range (Shift+arrows too)'), @('Del', 'Remove from the queue'), @('Esc', 'Cancel finding episodes, or getting the programs'), @('Alt', 'Show the letter for each button'))) {
    $row = $ui.KeyGrid.RowDefinitions.Count
    $ui.KeyGrid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition))
    for ($i = 0; $i -lt 2; $i++) {
        $t = New-Object Windows.Controls.TextBlock; $t.Text = $k[$i]; $t.Margin = '0,0,0,3'; $t.TextWrapping = 'Wrap'
        [Windows.Controls.Grid]::SetRow($t, $row); [Windows.Controls.Grid]::SetColumn($t, $i)
        [void]$ui.KeyGrid.Children.Add($t)
    }
}
$ui.GuideButton.Add_Click({ Start-Process 'https://github.com/phil2803/yt-dlp-sbsfix#readme' })
$ui.ReportButton.Add_Click({ Start-Process 'https://github.com/phil2803/yt-dlp-sbsfix/issues/new' })
# Versions only: nothing about the user, their folders or their login.
$ui.CopyButton.Add_Click({
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $app = Join-Path $scriptDir 'version.txt'
    $text = @("SBS downloader $(if (Test-Path -LiteralPath $app) { [IO.File]::ReadAllText($app).Trim() } else { '(no version)' })"
              "yt-dlp $(if ($script:here -and $script:here['yt-dlp']) { $script:here['yt-dlp'] } else { '(not known)' })"
              "Windows build $($os.CurrentBuild).$($os.UBR), PowerShell $($PSVersionTable.PSVersion)") -join "`r`n"
    try { [Windows.Clipboard]::SetText($text); Set-Status 'Copied. Paste it into your message.' } catch { Set-Status 'The clipboard is busy. Try again.' }
})
$ui.LinkBox.Add_KeyDown({ if ($_.Key -eq 'Return') { Add-FromBox; $_.Handled = $true } })

$ui.FindBox.Add_TextChanged({ Update-NewFilter })
$ui.PeriodBox.Add_SelectionChanged({ Update-NewFilter })
$ui.SiteBox.Add_SelectionChanged({ Update-NewFilter })
$ui.OlderBox.Add_Click({ Update-NewFilter })
$ui.RefreshButton.Add_Click({ Start-Refresh })
$ui.NewAddButton.Add_Click({
    $l = @(Get-Ticked $newTable)
    if (-not $l.Count) { Set-Status 'Tick some titles first (Ins ticks the selected ones).'; return }
    Update-Upcoming
    foreach ($r in $newTable.Rows) { if ($r.Tick) { Save-Name $r.Link $r.Title; $r.Tick = $false } }
    Update-NewCount
    # A film can wait in the queue, but a series has no episodes to list until it starts.
    $soon = @($l | Where-Object { $upcoming[$_] -and $upcoming[$_].Kind -eq 'Series' })
    $l = @($l | Where-Object { $soon -notcontains $_ })
    if ($l.Count) { Add-Links $l }
    if ($soon.Count) {
        $say = "$($upcoming[$soon[0]].Title) has no episodes yet. $(Get-StartText $soon[0]), so add it then."
        if ($soon.Count -gt 1) { $say = "$($soon.Count) series have no episodes yet. Add them once they start." }
        Set-Status $(if ($l.Count) { "$($ui.StatusText.Text) $say" } else { $say })
    }
})
function Open-Selected { if ($ui.NewGrid.SelectedItem) { Start-Process $ui.NewGrid.SelectedItem.Row.Link } }
$ui.NewOpenButton.Add_Click({ Open-Selected })

$ui.PickAllButton.Add_Click({ foreach ($r in $pickTable.Rows) { $r.Tick = ($r.Note -eq '') }; Update-PickCount })
$ui.PickNoneButton.Add_Click({ foreach ($r in $pickTable.Rows) { $r.Tick = $false }; Update-PickCount })
$ui.PickCancelButton.Add_Click({ Close-Pick; $ui.NewTab.IsSelected = $true; Set-Status '' })
$ui.PickAddButton.Add_Click({
    $l = @(Get-Ticked $pickTable)
    if (-not $l.Count) { Set-Status 'Tick some episodes first (Ins ticks the selected ones).'; return }
    $n = Add-ToQueue $l
    Close-Pick
    $ui.QueueTab.IsSelected = $true
    Set-Status "Added $n to the queue. Press Start when you're ready."
})

$ui.StartButton.Add_Click({ Start-Download })
$ui.StopButton.Add_Click({ $script:stopping = $true; Set-Status 'Stopping...'; Stop-Script $script:download })
$ui.UpButton.Add_Click({ Move-Selected -1 })
$ui.DownButton.Add_Click({ Move-Selected 1 })
function Get-Selected { foreach ($i in @($ui.QueueGrid.SelectedItems)) { $i.Row } }
# The folder download_sbs.ps1 uses for a link: a DEST line above it in the queue,
# or else the site's folder. Keep in step with Get-AutoDest there.
function Get-ItemFolder($link) {
    $base = @{}; foreach ($f in $folderKeys) { $base[$f[0]] = $f[2] }
    $dest = ''; $seen = $false
    foreach ($l in @(Get-QueueLines)) {
        if ($l -match '^\s*(\w+)\s*=\s*(.+)$' -and $base[$matches[1]]) { $base[$matches[1]] = $matches[2].Trim().TrimEnd('\', '/') }
        elseif (-not $seen -and $l -match '^\s*DEST[=:](.*)$') { $dest = $matches[1].Trim().TrimEnd('\', '/'); if ($dest -eq 'AUTO') { $dest = '' } }
        elseif ($l -eq $link) { $seen = $true }
    }
    if ($seen -and $dest) { return $dest }
    $show = { param($name) (Get-Culture).TextInfo.ToTitleCase($name.Replace('-', ' ')) }
    if ($link -match 'sbs\.com\.au/ondemand/tv-series/([^/?]+)') { return "$($base['sbstv'])\$(& $show $matches[1])" }
    if ($link -match 'sbs\.com\.au') { return $base['sbsmovies'] }
    if ($link -match 'iview\.abc\.net\.au/show/([^/?]+)') { return "$($base['iview'])\$(& $show $matches[1])" }
    if ($link -match 'iview\.abc\.net\.au') { return $base['iview'] }
    if ($link -match 'abc\.net\.au/listen/programs/([^/?]+)') { return "$($base['abclisten'])\$(& $show $matches[1])" }
    if ($link -match 'youtube\.com|youtu\.be') { return $base['youtube'] }
}
# The downloaded file, going by where it was saved, or else by its title.
function Find-ItemFile($link) {
    $plain = { param($t) ("$t" -replace '[^\p{L}\p{Nd}]', '').ToLowerInvariant() }
    $tries = @()
    if ($saved[$link]) { $tries += , @((Split-Path -Parent $saved[$link]), (Split-Path -Leaf $saved[$link])) }
    $f = Get-ItemFolder $link
    if ($f) { $tries += , @($f, (Get-LinkName $link)) }
    foreach ($t in $tries) {
        $want = & $plain $t[1]
        if (-not $want -or -not (Test-Path -LiteralPath $t[0])) { continue }
        $hit = Get-ChildItem -LiteralPath $t[0] -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -match '^\.(mkv|mp4|m4v|webm|mov|ts|mp3|m4a|aac|opus|ogg)$' -and $_.BaseName -notmatch '\.f[\w-]+$' -and (& $plain $_.BaseName) -eq $want } | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
}
# Shows the selected (or first ticked) item in Explorer.
function Open-ItemFolder {
    $row = @(Get-Selected)[0]
    if (-not $row) { $row = @($queueTable.Rows | Where-Object { $_.Tick })[0] }
    if ($row) {
        $file = Find-ItemFile $row.Link
        if ($file) { Start-Process explorer.exe "/select,`"$file`""; Set-Status "Opened the folder: $file"; return }
        $f = if ($row.Status -eq 'Done' -and $saved[$row.Link]) { Split-Path -Parent $saved[$row.Link] } else { Get-ItemFolder $row.Link }
        $why = if ($row.Status -eq 'Done') { "Couldn't find the file for $($row.Title), so it may have been moved or renamed. It was saved in $f" } else { "$($row.Title) isn't downloaded yet. It will go in $f" }
    } else {
        $f = $script:lastFolder; $why = "Opened the last folder used: $f"
        if (-not $f) { Set-Status 'Select an item in the queue first. This opens the folder it is in.'; return }
    }
    # A series folder is only made when its first episode downloads: open the one above.
    $open = $f
    while ($open -and -not (Test-Path -LiteralPath $open)) { $open = Split-Path -Parent $open }
    if ($open) { Start-Process explorer.exe "`"$open`""; Set-Status $why } else { Set-Status "Can't open $f. Is that drive connected?" }
}
# Removes the ticked items, or if nothing is ticked the selected ones.
function Remove-Chosen {
    $links = @(Get-Ticked $queueTable)
    if (-not $links.Count) { $links = @(Get-Selected | ForEach-Object { $_.Link }) }
    Remove-Links $links
}
function Remove-Links($links) {
    $links = @($links)
    if (-not $links.Count) { Set-Status 'Select or tick something in the queue first.'; return }
    $n = Remove-QueueRows $links
    if ($n -eq $links.Count) { Set-Status "Removed $n from the queue. Downloaded files are not touched." }
    elseif ($n) { Set-Status "Removed $n. The one downloading now was kept; press Stop first to remove it." }
}
function Set-QueueTicks($rows, [bool]$on) { foreach ($r in @($rows)) { $r.Tick = $on }; Update-QueueCount }
$ui.QueueAllButton.Add_Click({ Set-QueueTicks $queueTable.Rows $true })
$ui.QueueNoneButton.Add_Click({ Set-QueueTicks $queueTable.Rows $false })
$ui.MenuTick.Add_Click({ Set-QueueTicks @(Get-Selected) $true })
$ui.MenuUntick.Add_Click({ Set-QueueTicks @(Get-Selected) $false })
$ui.MenuRemove.Add_Click({ Remove-Links @(Get-Selected | ForEach-Object { $_.Link }) })
# Right-clicking a row outside the selection selects it, so the menu acts on it.
$ui.QueueGrid.Add_PreviewMouseRightButtonDown({
    $e = $_.OriginalSource
    while ($e -and $e -isnot [Windows.Controls.DataGridRow]) { $e = if ($e -is [Windows.Media.Visual]) { [Windows.Media.VisualTreeHelper]::GetParent($e) } }
    if ($e -and -not $e.IsSelected) { $this.UnselectAll(); $e.IsSelected = $true }
})
$ui.RemoveButton.Add_Click({ Remove-Chosen })
$ui.ClearButton.Add_Click({
    $l = @($queueTable.Rows | Where-Object { $_.Status -eq 'Done' } | ForEach-Object { $_.Link })
    if ($l.Count) { $n = Remove-QueueRows $l; Set-Status "Cleared $n finished item(s). The files are not touched." } else { Set-Status 'Nothing has finished yet.' }
})
$ui.FolderButton.Add_Click({ Open-ItemFolder })
$ui.SaveFoldersButton.Add_Click({ Save-Folders })
$ui.SaveLoginButton.Add_Click({ Save-Login })

# Space or Ins ticks every selected row; Ins on a single row also moves down one,
# as in a file manager. Shift+click on a tick box does the whole run
# from the last box clicked.
function Switch-Selected($grid, [bool]$step) {
    if (-not $grid.SelectedItems.Count) { return }
    $on = -not $grid.SelectedItems[0].Row.Tick
    foreach ($i in @($grid.SelectedItems)) { $i.Row.Tick = $on }
    $next = $grid.SelectedIndex + 1
    if ($step -and $grid.SelectedItems.Count -eq 1 -and $next -lt $grid.Items.Count) {
        $grid.SelectedIndex = $next
        $grid.ScrollIntoView($grid.Items[$next])
        $grid.CurrentCell = New-Object Windows.Controls.DataGridCellInfo($grid.Items[$next], $grid.Columns[1])
    }
    Update-NewCount; Update-PickCount; Update-QueueCount
}
$lastTick = @{}                                    # grid name -> row last clicked
function Set-TickRange($grid, $item, [bool]$shift) {
    $from = $lastTick[$grid.Name]; $lastTick[$grid.Name] = $item
    if (-not $shift -or -not $from) { return }
    $a = $grid.Items.IndexOf($from); $b = $grid.Items.IndexOf($item)
    if ($a -lt 0 -or $b -lt 0) { return }
    $on = $item.Row.Tick
    $rows = @(for ($i = [Math]::Min($a, $b); $i -le [Math]::Max($a, $b); $i++) { $grid.Items[$i].Row })
    foreach ($r in $rows) { $r.Tick = $on }
}
foreach ($g in $ui.NewGrid, $ui.PickGrid, $ui.QueueGrid) {
    $g.Add_PreviewKeyDown({ if ($_.Key -eq 'Space') { Switch-Selected $this $false; $_.Handled = $true } })
    $g.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler] {
        if ($_.OriginalSource -is [Windows.Controls.CheckBox]) {
            # A tick box takes the click for itself, so make its list the active one.
            [void]$this.Focus()
            Set-TickRange $this $_.OriginalSource.DataContext ([bool]([Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Shift))
        }
        Update-NewCount; Update-PickCount; Update-QueueCount
    })
}

$window.Add_PreviewKeyDown({
    $typing = [Windows.Input.Keyboard]::FocusedElement -is [Windows.Controls.Primitives.TextBoxBase] -or [Windows.Input.Keyboard]::FocusedElement -is [Windows.Controls.PasswordBox]
    $ctrl = [Windows.Input.Keyboard]::Modifiers -eq [Windows.Input.ModifierKeys]::Control
    # Ins and Del work wherever you last clicked, except in a box you can type in.
    if ([Windows.Input.Keyboard]::FocusedElement -eq $ui.LogBox) { $typing = $false }
    $grid = if ($ui.QueueTab.IsSelected) { $ui.QueueGrid } elseif ($ui.PickTab.IsSelected) { $ui.PickGrid } elseif ($ui.NewTab.IsSelected) { $ui.NewGrid }
    if ($_.Key -eq 'Insert' -and $grid -and -not $typing -and [Windows.Input.Keyboard]::Modifiers -eq [Windows.Input.ModifierKeys]::None) { Switch-Selected $grid $true; $_.Handled = $true }
    elseif ($_.Key -eq 'Delete' -and $ui.QueueTab.IsSelected -and -not $typing) { Remove-Chosen; $_.Handled = $true }
    elseif ($_.Key -eq 'F5') { Start-Refresh; $_.Handled = $true }
    elseif ($_.Key -eq 'F1') { $ui.HelpTab.IsSelected = $true; $_.Handled = $true }
    elseif ($_.Key -eq 'Escape' -and $script:expanding) { Stop-Listing; $_.Handled = $true }
    elseif ($_.Key -eq 'Escape' -and $script:fetcher) { Stop-Fetch; $_.Handled = $true }
    elseif ($_.Key -eq 'V' -and $ctrl -and -not $typing) { Add-FromClipboard; $_.Handled = $true }
})
$window.Add_PreviewDragOver({
    $ok = $false
    foreach ($f in 'UnicodeText', 'UniformResourceLocatorW', 'text/x-moz-url', 'FileDrop') { if ($_.Data.GetDataPresent($f)) { $ok = $true } }
    $_.Effects = if (-not $ok) { 'None' } elseif ($_.AllowedEffects -band [Windows.DragDropEffects]::Copy) { 'Copy' } else { 'Link' }
    $_.Handled = $true
})
$window.Add_PreviewDrop({ $_.Handled = $true; Add-Links @(Get-DroppedLinks $_.Data) })
$window.Add_Activated({ Sync-Queue; Update-Upcoming })
$window.Add_ContentRendered({
    [void](Confirm-Tools @('yt-dlp', 'ffmpeg') $null)
    if (-not $script:fetcher) { Start-UpdateCheck }
})
$window.Add_Closing({
    if ($script:download) {
        $a = [Windows.MessageBox]::Show($window, "A download is running. Stop it and close?`n`nIt carries on from the same place next time.", 'SBS downloader', 'YesNo', 'Question')
        if ($a -ne 'Yes') { $_.Cancel = $true; return }
    }
    $timer.Stop()
    if ($script:fetcher -and -not $script:updating) { try { $script:fetcher.Proc.Kill() } catch { } }
    foreach ($c in @($children)) { Stop-Script $c }
    foreach ($f in $runFile, $pickFile) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue } }
})
$window.Dispatcher.Add_UnhandledException({ Add-Log "Problem: $($_.Exception.Message)"; Set-Status "Problem: $($_.Exception.Message)"; $_.Handled = $true })

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($admin) { $ui.AdminBar.Visibility = 'Visible' }
# The desktop runs without administrator rights, so what it opens does too.
# This window stays until the new one is on the screen, which can take a while
# on a busy PC.
$reopenAt = $null; $reopenLook = Get-Date
# True once a window of this same script, started since the button was pressed, is up.
function Test-Reopened {
    foreach ($g in @(Get-Process -Name powershell -ErrorAction SilentlyContinue)) {
        if ($g.Id -eq $PID -or $g.MainWindowTitle -ne $window.Title -or $g.StartTime -lt $script:reopenAt) { continue }
        $c = [string](Get-CimInstance Win32_Process -Filter "ProcessId=$($g.Id)" -ErrorAction SilentlyContinue).CommandLine
        if ($c.IndexOf("$scriptDir\sbs_gui.ps1", [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}
function Watch-Reopen {
    if (-not $script:reopenAt -or ((Get-Date) - $script:reopenLook).TotalSeconds -lt 1) { return }
    $script:reopenLook = Get-Date
    if (Test-Reopened) { $script:reopenAt = $null; $window.Close(); return }
    if (((Get-Date) - $script:reopenAt).TotalMinutes -ge 5) {
        $script:reopenAt = $null; $ui.AdminButton.IsEnabled = $true
        Set-Status 'The new window did not open. Close this one and open sbs_gui.bat from File Explorer instead.'
    }
}
$ui.AdminButton.Add_Click({
    if ($script:download) { Set-Status 'Press Stop first, then Reopen normally. The download carries on from the same place.'; return }
    if ($script:fetcher) { Set-Status 'Still getting the programs. Reopen when they are ready.'; return }
    $script:reopenAt = Get-Date
    $bat = Join-Path $scriptDir 'sbs_gui.bat'
    try {
        $desk = (New-Object -ComObject Shell.Application).Windows().FindWindowSW(0, 0, 8, [ref]0, 1)
        $desk.Document.Application.ShellExecute($bat, '', $scriptDir, 'open', 0)
    } catch { Start-Process explorer.exe "`"$bat`"" }
    $ui.AdminButton.IsEnabled = $false
    Set-Status 'Reopening. This window closes when the new one is ready.'
})

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(100)
$timer.Add_Tick({ try { Receive-Children; Watch-Reopen } catch { Add-Log "Problem: $_"; Set-Status "Problem: $_" } })

# ---------------------------------------------------------------- start
if (Test-Path -LiteralPath $namesFile) {
    foreach ($l in @(Read-Lines $namesFile)) { $k, $v = $l -split "`t", 2; if ($v) { $names[$k] = $v } }
}
Get-ChildItem -Path (Join-Path $scriptDir 'sbs_gui_*.tmp') -ErrorAction SilentlyContinue |     # left by a crash
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } | Remove-Item -ErrorAction SilentlyContinue
Update-Have
Read-NewTitles                                     # first, so the queue knows what is not available yet
Read-Queue
Read-Settings
$newTable.DefaultView.Sort = 'Date DESC, Title ASC'
Update-PickCount
Update-Buttons
$timer.Start()
[void]$window.ShowDialog()
