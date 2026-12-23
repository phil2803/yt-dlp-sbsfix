# sbs_gui.ps1 - window version of the SBS / iView / ABC Listen / YouTube downloader.
# Start it with sbs_gui.bat.
#
# The window only collects links and shows progress. The work is done by the
# same scripts the menu uses, run hidden in the background:
#   scrape_sbs.ps1    turns a series, collection, program or channel into episodes
#   list_sbs.ps1      reads what's new on SBS
#   download_sbs.ps1  downloads the queue (sbs_queue.txt)
# BBC needs a UK VPN, so it stays in the menu.
#
# Keep this file plain ASCII: PowerShell 5.1 misreads anything else.

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Data
trap {
    [void][System.Windows.MessageBox]::Show("$_`n`n$($_.InvocationInfo.PositionMessage)", "SBS downloader could not start")
    exit 1
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$queueFile = Join-Path $scriptDir "sbs_queue.txt"
$runFile   = Join-Path $scriptDir "sbs_gui_run.tmp"
$pickFile  = Join-Path $scriptDir "sbs_gui_pick.tmp"
$namesFile = Join-Path $scriptDir "sbs_gui_names.txt"
$archive   = Join-Path $scriptDir "downloaded.txt"
$cacheFile = Join-Path $scriptDir "sbs_cache.json"
$loginFile = Join-Path $scriptDir "sbs_login.xml"
$utf8      = New-Object Text.UTF8Encoding $false
$ansi      = [Text.Encoding]::Default      # what Get-Content / Add-Content use for the queue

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
          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
            <Label Content="_Find:" Target="{Binding ElementName=FindBox}" Padding="0,5,8,5"/>
            <TextBox x:Name="FindBox" Width="220" AutomationProperties.Name="Find"/>
            <Label Content="Add_ed:" Target="{Binding ElementName=PeriodBox}" Padding="16,5,8,5"/>
            <ComboBox x:Name="PeriodBox" Width="140" VerticalContentAlignment="Center" AutomationProperties.Name="Added">
              <ComboBoxItem Content="Last 2 days" Tag="2"/>
              <ComboBoxItem Content="Last week" Tag="7" IsSelected="True"/>
              <ComboBoxItem Content="Last month" Tag="31"/>
              <ComboBoxItem Content="Last 6 months" Tag="183"/>
              <ComboBoxItem Content="Last year" Tag="366"/>
              <ComboBoxItem Content="Any date" Tag="0"/>
            </ComboBox>
            <CheckBox x:Name="OlderBox" IsChecked="True" Margin="16,0,0,0" VerticalAlignment="Center"
              Content="Include _older series SBS lists as recently added"
              ToolTip="Often a new season. SBS only gives the date the series first appeared."/>
          </DockPanel>
          <DockPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
            <Button x:Name="NewAddButton" Content="Add _ticked to queue"/>
            <Button x:Name="NewOpenButton" Content="Open _in browser"/>
            <Button x:Name="RefreshButton" Content="_Refresh from SBS (F5)"/>
            <TextBlock x:Name="NewCount" VerticalAlignment="Center" Margin="8,0,0,0" Foreground="#5A6068" TextTrimming="CharacterEllipsis"/>
          </DockPanel>
          <DataGrid x:Name="NewGrid" AutomationProperties.Name="New titles">
            <DataGrid.Columns>
              <DataGridTemplateColumn Width="44" CellTemplate="{StaticResource TickBox}" SortMemberPath="Tick"/>
              <DataGridTextColumn Header="Added" Width="110" Binding="{Binding Date, StringFormat='d MMM yyyy'}" SortMemberPath="Date"/>
              <DataGridTextColumn Header="Title" Width="*" Binding="{Binding Title}"/>
              <DataGridTextColumn Header="Type" Width="90" Binding="{Binding Kind}"/>
              <DataGridTextColumn Header="Year" Width="64" Binding="{Binding Year}"/>
              <DataGridTextColumn Header="Note" Width="140" Binding="{Binding Note}"/>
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
    </TabControl>
  </DockPanel>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in $xaml.SelectNodes("//*[@*[local-name()='Name' and namespace-uri()='http://schemas.microsoft.com/winfx/2006/xaml']]")) {
    $name = $n.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $ui[$name] = $window.FindName($name)
}

# ---------------------------------------------------------------- shared state
$newTable = New-Object Data.DataTable
foreach ($c in @(@('Tick', [bool]), @('Date', [datetime]), @('Title', [string]), @('Kind', [string]), @('Year', [string]), @('Note', [string]), @('Link', [string]))) { [void]$newTable.Columns.Add($c[0], $c[1]) }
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
$download   = $null
$current    = $null                                # link now downloading
$settled    = $false                               # its result is already known
$stopping   = $false
$running    = @{}                                 # links in this run
$lastError  = ''
$lastFolder = ''
$secret     = ''
$refreshing = $false

function Set-Status($text) { $ui.StatusText.Text = $text }
function Add-Log($text) {
    if ($ui.LogBox.LineCount -gt 3000) { $ui.LogBox.Clear() }
    $ui.LogBox.AppendText("$text`r`n")
    $ui.LogBox.ScrollToEnd()
}
function Update-Buttons {
    $ui.StartButton.IsEnabled   = -not $script:download
    $ui.StopButton.IsEnabled    = [bool]$script:download
    $ui.RefreshButton.IsEnabled = -not $script:refreshing
    $ui.CancelButton.Visibility = if ($script:expanding) { 'Visible' } else { 'Collapsed' }
    $ui.BusyBar.Visibility = if ($children.Count) { 'Visible' } else { 'Hidden' }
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
    $have.Clear()
    if (Test-Path -LiteralPath $archive) { foreach ($l in [IO.File]::ReadAllLines($archive)) { [void]$have.Add($l.Trim()) } }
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
    $old = @{}
    foreach ($r in $queueTable.Rows) { $old[$r.Link] = @($r.Status, $r.Pct, $r.Detail, $r.Tick) }
    $queueTable.Rows.Clear()
    $script:queueTail = ''; $script:queueStamp = $null
    if (-not (Test-Path -LiteralPath $queueFile)) { return }
    $script:queueStamp = (Get-Item -LiteralPath $queueFile).LastWriteTimeUtc
    $pre = @()
    foreach ($line in [IO.File]::ReadAllLines($queueFile, $ansi)) {
        if (-not (Test-IsLink $line)) { $pre += $line; continue }
        $link = $line.Trim()
        $s = $old[$link]
        if (-not $s) { if (Test-Have $link) { $s = @('Done', 100, 'Already downloaded') } else { $s = @('Waiting', 0, '') } }
        [void]$queueTable.Rows.Add($link, (Get-LinkName $link), $s[0], $s[1], $s[2], ($pre -join "`n"), [bool]$s[3])
        $pre = @()
    }
    $script:queueTail = $pre -join "`n"
}
function Get-QueueLines([scriptblock]$want) {
    foreach ($r in $queueTable.Rows) {
        if ($r.Pre) { $r.Pre -split "`n" }
        if (-not $want -or (& $want $r)) { $r.Link }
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
        $s = if (Test-Have $link) { @('Done', 100, 'Already downloaded') } else { @('Waiting', 0, '') }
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
        if ($script:download -and $link -eq $script:current) { Set-Status 'That one is downloading now. Press Stop first.'; continue }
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
            break
        }
    }
    if ($gone) { Save-Queue }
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
    Start-NextExpand
}
function Start-NextExpand {
    if ($script:expanding -or -not $toExpand.Count) { return }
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
            if ($known[$link]) { continue }
            $known[$link] = $true; $links += $link
            Save-Name $link $title
        }
        if ($links.Count -eq 1 -and $pickTable.Rows.Count -eq 0 -and (Get-LinkKind $links[0]).Kind -eq 'single') {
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
    $r = Find-QueueRow $link
    if ($r) { foreach ($k in $values.Keys) { $r[$k] = $values[$k] } }
}
function Complete-Current($status, $detail) {
    if ($script:current -and -not $script:settled) {
        # yt-dlp can hit an error and still report success, so believe downloaded.txt.
        if ($status -eq 'Done' -and -not $detail) {
            Read-Archive
            $id = Get-LinkId $script:current
            if ($(if ($id) { -not $have.Contains($id) } else { [bool]$script:lastError })) {
                $status = 'Failed'; $detail = if ($script:lastError) { $script:lastError } else { 'Did not finish' }
            }
        }
        $v = @{ Status = $status; Detail = $detail }
        if ($status -eq 'Done') { $v.Pct = 100 }
        Set-Row $script:current $v
    }
    $script:settled = $true
}
function Start-Download([bool]$retryFailed) {
    if ($script:download) { return }
    Sync-Queue
    $wanted = @{}
    foreach ($r in $queueTable.Rows) {
        if ($r.Status -eq 'Waiting' -or ($retryFailed -and $r.Status -in 'Failed', 'Stopped')) { $wanted[$r.Link] = $true }
    }
    if (-not $wanted.Count) { if ($retryFailed) { Set-Status 'Nothing is waiting in the queue.' }; return }
    $vars = @{}
    if (@($wanted.Keys | Where-Object { $_ -match 'sbs\.com\.au' }).Count) {
        $login = Get-Login
        if (-not $login -and -not (Test-ScriptLogin)) {
            $ui.SettingsTab.IsSelected = $true
            Set-Status 'SBS needs a free On Demand login. Fill it in here, press Save login, then Start again.'
            return
        }
        if ($login) {
            $vars = @{ SBS_GUI_USER = $login.UserName; SBS_GUI_PASS = $login.Password }
            $script:secret = $login.Password
        }
    }
    foreach ($l in $wanted.Keys) { Set-Row $l @{ Status = 'Waiting'; Pct = 0; Detail = '' } }
    [IO.File]::WriteAllLines($runFile, [string[]]@(Get-QueueLines { param($r) $wanted.ContainsKey($r.Link) }), $ansi)
    $script:running = $wanted
    $script:current = $null; $script:settled = $true; $script:stopping = $false; $script:lastError = ''
    Set-Status "Downloading $($wanted.Count) item(s)..."
    $script:download = Start-Script 'download_sbs.ps1' @('-Queue', "`"$runFile`"", '-NoPause') $vars ${function:Read-DownloadLine} ${function:Complete-Download}
    Update-Buttons
}
function Read-DownloadLine($line) {
    if ($script:secret) { $line = $line.Replace($script:secret, '********') }
    if ($line -match '^\[download\]\s+([\d.]+)%\s*(.*)$') {
        # yt-dlp reports the video, then the sound, then finishes up.
        $pct = [double]::Parse($matches[1], [Globalization.CultureInfo]::InvariantCulture)
        $more = $matches[2] -replace '\(frag.*$', '' -replace '~\s*', '' -replace '\s+', ' '
        Set-Row $script:current @{ Pct = $pct; Detail = "$pct% $more".Trim() }
        return
    }
    Add-Log $line
    if ($line -match '^Downloading: (.+)$') {
        $link = $matches[1]
        Complete-Current 'Done' ''
        $script:current = $link; $script:settled = $false; $script:lastError = ''
        Set-Row $link @{ Status = 'Downloading'; Pct = 0; Detail = 'Starting...' }
        Set-Status "Downloading: $(Get-LinkName $link)"
    } elseif ($line -match '^\s+-> (.+)$') { $script:lastFolder = $matches[1] }
    elseif ($line -match '^ABC Listen: \d+ episode') {
        foreach ($r in $queueTable.Rows) {
            if ($script:running.ContainsKey($r.Link) -and $r.Status -eq 'Waiting' -and $r.Link -match 'abc\.net\.au/listen/') { $r.Status = 'Downloading'; $r.Detail = 'Several at once, no percentage' }
        }
        Set-Status $line
    }
    elseif ($line -match '^\[\d+/\d+\] NO AUDIO (\S+)') { Set-Row $matches[1] @{ Status = 'Failed'; Detail = 'This page has no audio' } }
    elseif ($line -match '^\[\d+/\d+\] FAILED\s+(\S+)\s*(.*)$') { Set-Row $matches[1] @{ Status = 'Failed'; Detail = $matches[2] } }
    elseif ($line -match '^\[(\d+/\d+)\] OK') { Set-Status "ABC Listen: $($matches[1]) fetched" }
    elseif ($line -match '^Skipping \(no audio.*?\): (.+)$') { Set-Row $matches[1] @{ Status = 'Failed'; Detail = 'This page has no audio' } }
    elseif ($line -match '^Skipping \(.*?\): (.+)$') { Set-Row $matches[1] @{ Status = 'Done'; Pct = 100; Detail = 'Already downloaded' } }
    elseif ($line -match 'has already been recorded in the archive') { Complete-Current 'Done' 'Already downloaded' }
    elseif ($line -match '^FAILED after') { Complete-Current 'Failed' $script:lastError }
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
    if (Test-Path -LiteralPath $runFile) { Remove-Item -LiteralPath $runFile }
    if ($script:stopping) {
        Complete-Current 'Stopped' 'Start carries on from here'
        Set-Status 'Stopped. Press Start to carry on.'
    } elseif ($code -ne 0) {
        Complete-Current 'Failed' $script:lastError
        Set-Status "The downloader stopped early. $($script:lastError)"
    } else { Complete-Current 'Done' '' }
    $script:current = $null
    Read-Archive
    foreach ($r in $queueTable.Rows) {                # ABC Listen, if fetched as a batch
        if ($r.Status -ne 'Downloading') { continue }
        if (Test-Have $r.Link) { $r.Status = 'Done'; $r.Pct = 100; $r.Detail = '' }
        elseif ($script:stopping) { $r.Status = 'Stopped'; $r.Detail = 'Start carries on from here' }
        else { $r.Status = 'Failed'; $r.Detail = 'Did not finish' }
    }
    Update-Buttons
    if ($script:stopping -or $code -ne 0) { return }
    Start-Download $false                             # anything added in the meantime
    if (-not $script:download) {
        $f = @($queueTable.Rows | Where-Object { $_.Status -eq 'Failed' }).Count
        Set-Status $(if ($f) { "Finished, but $f failed. Press Start to try them again." } else { 'All downloads finished.' })
    }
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
    if ($days) {
        $since = (Get-Date).AddDays(-$days).ToString('MM/dd/yyyy HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        $p = "Date >= #$since#"
        if ($ui.OlderBox.IsChecked) { $p = "($p OR (Note <> '' AND Kind = 'Series'))" }
        $parts += $p
    }
    $newTable.DefaultView.RowFilter = $parts -join ' AND '
    Update-NewCount
}
function Update-NewCount {
    if (-not $newTable.Rows.Count) { $ui.NewCount.Text = 'No list yet. Press Refresh; it takes a minute or two.'; return }
    $ui.NewCount.Text = "$($newTable.DefaultView.Count) shown, $(@(Get-Ticked $newTable).Count) ticked. Read from SBS $((Get-Item -LiteralPath $cacheFile).LastWriteTime.ToString('d MMM h:mm tt'))"
}
function Read-NewTitles {
    if (-not (Test-Path -LiteralPath $cacheFile)) { Update-NewCount; return }
    $items = @([IO.File]::ReadAllText($cacheFile) | ConvertFrom-Json | ForEach-Object { $_ })
    $now = Get-Date
    $newTable.BeginLoadData()
    $newTable.Rows.Clear()
    foreach ($t in $items) {
        $start = $t.Start
        if ($start -isnot [datetime]) { $start = [datetime]::Parse($start, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
        $start = $start.ToLocalTime()
        if ($start -gt $now) { continue }             # listed, but not available yet
        [void]$newTable.Rows.Add($false, $start, $t.Title, $t.Kind, "$($t.Year)", $(if ($t.Recent) { 'Recently added' } else { '' }), $t.Link)
    }
    $newTable.EndLoadData()
    Update-NewFilter
}
function Start-Refresh {
    if ($script:refreshing) { return }
    $script:refreshing = $true; $script:refreshSaid = @()
    $script:refreshFrom = Get-Date
    Set-Status 'Reading SBS (a minute or two)...'
    [void](Start-Script 'list_sbs.ps1' @('-Days', '0', '-NoOpen', '-Refresh', '-CacheOnly') @{} {
        param($line) Add-Log $line; $script:refreshSaid += $line
    } {
        param($code)
        $script:refreshing = $false
        if ($code -eq 0 -and (Test-Path -LiteralPath $cacheFile) -and (Get-Item -LiteralPath $cacheFile).LastWriteTime -ge $script:refreshFrom.AddSeconds(-2)) {
            Read-NewTitles
            Set-Status "Read $($newTable.Rows.Count) titles from SBS."
        } elseif ($script:refreshSaid -match 'refusing requests') {
            Set-Status 'SBS is refusing requests for now, usually because too many were sent. Try again in a few hours. The old list is kept.'
        } else { Set-Status 'SBS could not be read completely, so the old list is kept. The log on the Queue tab has the details.' }
    })
}

# ---------------------------------------------------------------- settings
# Folders live in sbs_queue.txt as "sbstv = D:\...", the same as for the menu.
$folderKeys = @(@('sbstv', 'SBS series', 'D:\video\sbs\tv'), @('sbsmovies', 'SBS films', 'D:\video\sbs\movies'), @('iview', 'iView', 'D:\video\iview'),
                @('youtube', 'YouTube', 'D:\video\youtube'), @('abclisten', 'ABC Listen', 'D:\audio\abc listen'))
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
    if (Test-Path -LiteralPath $queueFile) { $lines = [IO.File]::ReadAllLines($queueFile, $ansi) }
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
    Set-Status 'Folders saved. They apply from the next Start.'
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
$ui.CancelButton.Add_Click({ Stop-Listing })
$ui.PasteButton.Add_Click({ Add-FromClipboard })
$ui.LinkBox.Add_KeyDown({ if ($_.Key -eq 'Return') { Add-FromBox; $_.Handled = $true } })

$ui.FindBox.Add_TextChanged({ Update-NewFilter })
$ui.PeriodBox.Add_SelectionChanged({ Update-NewFilter })
$ui.OlderBox.Add_Click({ Update-NewFilter })
$ui.RefreshButton.Add_Click({ Start-Refresh })
$ui.NewAddButton.Add_Click({
    $l = @(Get-Ticked $newTable)
    if (-not $l.Count) { Set-Status 'Tick some titles first (Ins ticks the selected ones).'; return }
    foreach ($r in $newTable.Rows) { if ($r.Tick) { Save-Name $r.Link $r.Title; $r.Tick = $false } }
    Update-NewCount
    Add-Links $l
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

$ui.StartButton.Add_Click({ Start-Download $true })
$ui.StopButton.Add_Click({ $script:stopping = $true; Set-Status 'Stopping...'; Stop-Script $script:download })
$ui.UpButton.Add_Click({ Move-Selected -1 })
$ui.DownButton.Add_Click({ Move-Selected 1 })
# Removes these links, or the ticked ones, or if nothing is ticked the selected ones.
function Remove-Chosen([string[]]$links) {
    if (-not $links) { $links = @(Get-Ticked $queueTable) }
    if (-not $links) { $links = @($ui.QueueGrid.SelectedItems | ForEach-Object { $_.Row.Link }) }
    if (-not $links) { Set-Status 'Select or tick something in the queue first.'; return }
    $n = Remove-QueueRows $links
    Update-QueueCount
    if ($n -eq $links.Count) { Set-Status "Removed $n from the queue. Downloaded files are not touched." }
    elseif ($n) { Set-Status "Removed $n. The one downloading now was kept; press Stop first to remove it." }
}
function Set-QueueTicks($rows, [bool]$on) { foreach ($r in @($rows)) { $r.Tick = $on }; Update-QueueCount }
$ui.QueueAllButton.Add_Click({ Set-QueueTicks $queueTable.Rows $true })
$ui.QueueNoneButton.Add_Click({ Set-QueueTicks $queueTable.Rows $false })
$ui.MenuTick.Add_Click({ Set-QueueTicks @($ui.QueueGrid.SelectedItems | ForEach-Object { $_.Row }) $true })
$ui.MenuUntick.Add_Click({ Set-QueueTicks @($ui.QueueGrid.SelectedItems | ForEach-Object { $_.Row }) $false })
$ui.MenuRemove.Add_Click({ Remove-Chosen @($ui.QueueGrid.SelectedItems | ForEach-Object { $_.Row.Link }) })
$ui.RemoveButton.Add_Click({ Remove-Chosen })
$ui.ClearButton.Add_Click({
    $l = @($queueTable.Rows | Where-Object { $_.Status -eq 'Done' } | ForEach-Object { $_.Link })
    if ($l.Count) { $n = Remove-QueueRows $l; Set-Status "Cleared $n finished item(s). The files are not touched." } else { Set-Status 'Nothing has finished yet.' }
})
$ui.FolderButton.Add_Click({
    $f = if ($script:lastFolder) { $script:lastFolder } else { $folderBoxes['sbstv'].Text }
    if (Test-Path -LiteralPath $f) { Start-Process explorer.exe "`"$f`"" } else { Set-Status "Not there yet: $f" }
})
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
    elseif ($_.Key -eq 'Escape' -and $script:expanding) { Stop-Listing; $_.Handled = $true }
    elseif ($_.Key -eq 'V' -and $ctrl -and -not $typing) { Add-FromClipboard; $_.Handled = $true }
})
$window.Add_PreviewDragOver({
    $ok = $false
    foreach ($f in 'UnicodeText', 'UniformResourceLocatorW', 'text/x-moz-url', 'FileDrop') { if ($_.Data.GetDataPresent($f)) { $ok = $true } }
    $_.Effects = if (-not $ok) { 'None' } elseif ($_.AllowedEffects -band [Windows.DragDropEffects]::Copy) { 'Copy' } else { 'Link' }
    $_.Handled = $true
})
$window.Add_PreviewDrop({ $_.Handled = $true; Add-Links @(Get-DroppedLinks $_.Data) })
$window.Add_Activated({ Sync-Queue })
$window.Add_Closing({
    if ($script:download) {
        $a = [Windows.MessageBox]::Show($window, "A download is running. Stop it and close?`n`nIt carries on from the same place next time.", 'SBS downloader', 'YesNo', 'Question')
        if ($a -ne 'Yes') { $_.Cancel = $true; return }
    }
    $timer.Stop()
    foreach ($c in @($children)) { Stop-Script $c }
    foreach ($f in $runFile, $pickFile) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue } }
})
$window.Dispatcher.Add_UnhandledException({ Add-Log "Problem: $($_.Exception.Message)"; Set-Status "Problem: $($_.Exception.Message)"; $_.Handled = $true })

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($admin) { $ui.AdminBar.Visibility = 'Visible' }
# The desktop runs without administrator rights, so what it opens does too.
$ui.AdminButton.Add_Click({
    $bat = Join-Path $scriptDir 'sbs_gui.bat'
    try {
        $desk = (New-Object -ComObject Shell.Application).Windows().FindWindowSW(0, 0, 8, [ref]0, 1)
        $desk.Document.Application.ShellExecute($bat, '', $scriptDir, 'open', 0)
    } catch { Start-Process explorer.exe "`"$bat`"" }
    $window.Close()
})

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(100)
$timer.Add_Tick({ try { Receive-Children } catch { Add-Log "Problem: $_"; Set-Status "Problem: $_" } })

# ---------------------------------------------------------------- start
if (Test-Path -LiteralPath $namesFile) {
    foreach ($l in [IO.File]::ReadAllLines($namesFile, $utf8)) { $k, $v = $l -split "`t", 2; if ($v) { $names[$k] = $v } }
}
Read-Archive
Read-Queue
Read-Settings
Read-NewTitles
$newTable.DefaultView.Sort = 'Date DESC, Title ASC'
Update-PickCount
Update-Buttons
$timer.Start()
[void]$window.ShowDialog()
