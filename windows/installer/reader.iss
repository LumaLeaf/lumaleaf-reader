#define ReaderName "LumaLeaf Reader"
#define ReaderExe "lumaleaf_reader.exe"
#define ReaderUrl "https://github.com/LumaLeaf/lumaleaf-reader"

[Setup]
#ifdef IsolatedTest
AppId=LumaLeaf.Reader.InstallationTest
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
en.NewerInstalled=A newer version is already installed in this folder. Please use a newer installer.
zh.NewerInstalled=该目录已安装更高版本的 LumaLeaf Reader，请使用更新的安装包。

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

#ifndef IsolatedTest
[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked
Name: "openwith"; Description: "{cm:AddOpenWith}"

[Icons]
Name: "{userprograms}\{#ReaderName}"; Filename: "{app}\{#ReaderExe}"; WorkingDir: "{app}"
Name: "{userdesktop}\{#ReaderName}"; Filename: "{app}\{#ReaderExe}"; WorkingDir: "{app}"; Tasks: desktopicon

[Registry]
; Offer the app without touching .pdf's default value or Explorer's UserChoice.
Root: HKCU; Subkey: "Software\Classes\LumaLeaf.Reader.PDF"; ValueType: string; ValueName: ""; ValueData: "PDF document"; Flags: uninsdeletekey; Tasks: openwith
Root: HKCU; Subkey: "Software\Classes\LumaLeaf.Reader.PDF\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\{#ReaderExe}"",0"; Tasks: openwith
Root: HKCU; Subkey: "Software\Classes\LumaLeaf.Reader.PDF\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#ReaderExe}"" ""%1"""; Tasks: openwith
Root: HKCU; Subkey: "Software\Classes\.pdf\OpenWithProgids"; ValueType: string; ValueName: "LumaLeaf.Reader.PDF"; ValueData: ""; Flags: uninsdeletevalue; Tasks: openwith
Root: HKCU; Subkey: "Software\Classes\.pdf\OpenWithProgids"; ValueName: "LumaLeaf.Reader.PDF"; Flags: deletevalue; Tasks: not openwith
Root: HKCU; Subkey: "Software\Classes\LumaLeaf.Reader.PDF"; Flags: deletekey; Tasks: not openwith

[Run]
Filename: "{app}\{#ReaderExe}"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,{#ReaderName}}"; Flags: postinstall nowait skipifsilent
#endif

[Code]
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
