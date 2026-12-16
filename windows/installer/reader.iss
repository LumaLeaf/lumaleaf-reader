#define ReaderName "LumaLeaf Reader"
#define ReaderExe "lumaleaf_reader.exe"
#define ReaderUrl "https://github.com/LumaLeaf/lumaleaf-reader"

; Registration identity. Do not change the stable ProgID or registered name:
; Windows remembers them per user.
#ifdef IsolatedTest
  #define ClassesRoot "Software\LumaLeaf\ReaderIsolatedTest\Classes"
  #define CapabilitiesRoot "Software\LumaLeaf\ReaderIsolatedTest\Capabilities"
  #define RegisteredApplicationsRoot "Software\LumaLeaf\ReaderIsolatedTest\RegisteredApplications"
#else
  #define ClassesRoot "Software\Classes"
  #define CapabilitiesRoot "Software\LumaLeaf\Reader\Capabilities"
  #define RegisteredApplicationsRoot "Software\RegisteredApplications"
#endif

[Setup]
#ifdef IsolatedTest
#ifndef TestAppId
  #define TestAppId "LumaLeaf.Reader.InstallationTest"
#endif
AppId={#TestAppId}
CreateUninstallRegKey=no
UsePreviousAppDir=no
DefaultDirName={tmp}\LumaLeaf Isolated Test
#else
AppId={{7B33190C-480A-400E-A4E4-6196CACCE4A8}
DefaultDirName={localappdata}\Programs\{#ReaderName}
ChangesAssociations=yes
#endif
AppName={#ReaderName}
AppVersion={#ReaderVersion}
AppPublisher=LumaLeaf
AppPublisherURL={#ReaderUrl}
AppSupportURL={#ReaderUrl}/issues
AppUpdatesURL={#ReaderUrl}/releases/latest
VersionInfoVersion={#ReaderVersion}.0
VersionInfoDescription={#ReaderName} Setup
VersionInfoProductName={#ReaderName}
UninstallDisplayIcon={app}\{#ReaderExe}
SetupIconFile=..\runner\resources\app_icon.ico
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
WizardStyle=modern dynamic
DisableProgramGroupPage=yes
DisableDirPage=auto
DisableReadyPage=yes
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
CloseApplicationsFilter={#ReaderExe}
RestartApplications=no
ShowLanguageDialog=no

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "zh"; MessagesFile: "{#ChineseMessages}"

[CustomMessages]
en.AddOpenWith=Show LumaLeaf Reader in the PDF Open with menu
zh.AddOpenWith=在 PDF 文件的“打开方式”中显示 LumaLeaf Reader
en.AppDescription=Read and view PDF documents with LumaLeaf Reader.
zh.AppDescription=使用 LumaLeaf Reader 阅读和查看 PDF 文档。
en.DefaultAppsLink=Set default PDF app in Windows
zh.DefaultAppsLink=在 Windows 中设置默认 PDF 应用
en.NewerInstalled=A newer version is already installed in this folder. Please use a newer installer.
zh.NewerInstalled=该目录已安装更高版本的 LumaLeaf Reader，请使用更新的安装包。
en.RemoveAssociationWarning=If LumaLeaf Reader is your default PDF app, removing its registration makes the .pdf association stop working until Windows or another app takes over. Continue?
zh.RemoveAssociationWarning=如果 LumaLeaf Reader 当前是默认 PDF 应用，撤销注册会使 .pdf 关联失效，直到 Windows 或另一个应用接管。是否继续？
en.UninstallAssociationWarning=LumaLeaf Reader is registered as a PDF app. Uninstalling removes only its own entries; Windows keeps your current default choice untouched. Continue?
zh.UninstallAssociationWarning=LumaLeaf Reader 已注册为 PDF 应用。卸载只移除本应用自己的条目，不会改动你在 Windows 中当前的选择。是否继续？

[Files]
Source: "{#ReleaseDir}\{#ReaderExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ReleaseDir}\*.dll"; Excludes: "msvcp140.dll,vcruntime140.dll,vcruntime140_1.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#CrtDir}\msvcp140.dll"; DestDir: "{app}"
Source: "{#CrtDir}\vcruntime140.dll"; DestDir: "{app}"
Source: "{#CrtDir}\vcruntime140_1.dll"; DestDir: "{app}"
Source: "{#ReleaseDir}\native_assets.json"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#ReleaseDir}\data\*"; DestDir: "{app}\data"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "lumaleaf-installed.marker"; DestDir: "{app}"; Flags: ignoreversion

#if !FileExists(ReleaseDir + "\native_assets.json")
[InstallDelete]
Type: files; Name: "{app}\native_assets.json"; Check: FileExists(ExpandConstant('{app}\lumaleaf-installed.marker'))
#endif

[Tasks]
#ifndef IsolatedTest
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked
#endif
Name: "openwith"; Description: "{cm:AddOpenWith}"

#ifndef IsolatedTest
[Icons]
Name: "{userprograms}\{#ReaderName}"; Filename: "{app}\{#ReaderExe}"; WorkingDir: "{app}"
Name: "{userdesktop}\{#ReaderName}"; Filename: "{app}\{#ReaderExe}"; WorkingDir: "{app}"; Tasks: desktopicon
#endif

[Registry]
; Offer the app without touching .pdf's default value or Explorer's UserChoice.
; Every value stays optional through the "openwith" task; cleanup is done in
; [Code] only while this installation still owns the command.
Root: HKCU; Subkey: "{#ClassesRoot}\LumaLeaf.Reader.PDF"; ValueType: string; ValueName: ""; ValueData: "PDF document"; Tasks: openwith
Root: HKCU; Subkey: "{#ClassesRoot}\LumaLeaf.Reader.PDF\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\{#ReaderExe}"",-102"; Tasks: openwith
Root: HKCU; Subkey: "{#ClassesRoot}\LumaLeaf.Reader.PDF\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#ReaderExe}"" ""%1"""; Tasks: openwith
Root: HKCU; Subkey: "{#ClassesRoot}\.pdf\OpenWithProgids"; ValueType: string; ValueName: "LumaLeaf.Reader.PDF"; ValueData: ""; Tasks: openwith
Root: HKCU; Subkey: "{#RegisteredApplicationsRoot}"; ValueType: string; ValueName: "LumaLeaf Reader"; ValueData: "{#CapabilitiesRoot}"; Tasks: openwith
Root: HKCU; Subkey: "{#CapabilitiesRoot}"; ValueType: string; ValueName: "ApplicationName"; ValueData: "LumaLeaf Reader"; Tasks: openwith
Root: HKCU; Subkey: "{#CapabilitiesRoot}"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "{cm:AppDescription}"; Tasks: openwith
Root: HKCU; Subkey: "{#CapabilitiesRoot}"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: """{app}\{#ReaderExe}"",0"; Tasks: openwith
Root: HKCU; Subkey: "{#CapabilitiesRoot}"; ValueType: string; ValueName: "InstallPath"; ValueData: "{app}"; Tasks: openwith
Root: HKCU; Subkey: "{#CapabilitiesRoot}\FileAssociations"; ValueType: string; ValueName: ".pdf"; ValueData: "LumaLeaf.Reader.PDF"; Tasks: openwith

#ifndef IsolatedTest
[Run]
; The finish-page link is a separate opt-in. It never runs after a silent,
; upgrade, repair or unregistered install.
Filename: "ms-settings:defaultapps"; Description: "{cm:DefaultAppsLink}"; Flags: postinstall shellexec runasoriginaluser nowait skipifsilent unchecked; Check: OfferDefaultApps
Filename: "{app}\{#ReaderExe}"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,{#ReaderName}}"; Flags: postinstall nowait skipifsilent
#endif

[Code]
const
  AssociationClasses = '{#ClassesRoot}';
  AssociationCapabilities = '{#CapabilitiesRoot}';
  AssociationRegisteredApps = '{#RegisteredApplicationsRoot}';
  AssociationProgId = 'LumaLeaf.Reader.PDF';
  AssociationRegisteredName = 'LumaLeaf Reader';
  AssociationOpenWith = '{#ClassesRoot}\.pdf\OpenWithProgids';
  UserChoicePath = 'Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.pdf\UserChoice';
#ifdef IsolatedTest
  IsolatedBuild = True;
#else
  IsolatedBuild = False;
#endif

var
  WasInstalled: Boolean;

function InitializeSetup(): Boolean;
begin
  WasInstalled := False;
  Result := True;
end;

function OwnsAssociation(): Boolean;
var
  InstalledTo: String;
begin
  // The install path is written next to the capabilities. It is compared with
  // this installation's own directory, never with another app's command.
  Result := RegQueryStringValue(HKCU, AssociationCapabilities, 'InstallPath',
    InstalledTo) and
    (CompareText(InstalledTo, ExpandConstant('{app}')) = 0);
end;

function MayBeDefault(): Boolean;
var
  Value: String;
begin
  Result := RegQueryStringValue(HKCU, UserChoicePath, 'ProgId', Value) and
    (CompareText(Value, AssociationProgId) = 0);
end;

procedure RemoveOwnedAssociation();
begin
  Log('Association cleanup for: ' + ExpandConstant('{app}'));
  // A newer copy may own the same ProgID. If its command is registered, the
  // old uninstaller or an unselected optional task must leave everything alone.
  if not OwnsAssociation() then
  begin
    Log('Association not owned; nothing removed.');
    Exit;
  end;
  Log('Association owned; removing this copy''s values.');
  RegDeleteValue(HKCU, AssociationOpenWith, AssociationProgId);
  RegDeleteValue(HKCU, AssociationRegisteredApps, AssociationRegisteredName);
  if RegKeyExists(HKCU, AssociationCapabilities) then
    RegDeleteKeyIncludingSubkeys(HKCU, AssociationCapabilities);
  if RegKeyExists(HKCU, AssociationClasses + '\' + AssociationProgId) then
    RegDeleteKeyIncludingSubkeys(HKCU, AssociationClasses + '\' + AssociationProgId);
end;

function OfferDefaultApps(): Boolean;
begin
  Result := (not WasInstalled) and WizardIsTaskSelected('openwith');
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if IsolatedBuild or WizardSilent or (CurPageID <> wpSelectTasks) then
    Exit;
  WasInstalled := FileExists(ExpandConstant('{app}\lumaleaf-installed.marker'));
  if (not WizardIsTaskSelected('openwith')) and OwnsAssociation() and
     MayBeDefault() then
    Result := MsgBox(ExpandConstant('{cm:RemoveAssociationWarning}'),
      mbConfirmation, MB_YESNO) = IDYES;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  Log('CurStepChanged: ' + IntToStr(Ord(CurStep)));
  if CurStep = ssInstall then
    WasInstalled := FileExists(ExpandConstant('{app}\lumaleaf-installed.marker'));
  if (CurStep = ssPostInstall) and (not WizardIsTaskSelected('openwith')) then
    RemoveOwnedAssociation();
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
  if IsolatedBuild or UninstallSilent then
    Exit;
  if OwnsAssociation() and MayBeDefault() then
    Result := MsgBox(ExpandConstant('{cm:UninstallAssociationWarning}'),
      mbConfirmation, MB_YESNO) = IDYES;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
    RemoveOwnedAssociation();
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Existing, Incoming: Int64;
begin
  Result := '';
  { Compare the three release components only, allowing same-version repairs. }
  if GetPackedVersion(ExpandConstant('{app}\{#ReaderExe}'), Existing) and
     StrToVersion('{#ReaderVersion}.65535', Incoming) and
     (ComparePackedVersion(Existing, Incoming) > 0) then
    Result := CustomMessage('NewerInstalled');
end;
