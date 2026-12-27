; Bộ cài UTube Rust. Build: ISCC.exe /DExe=<đường dẫn utube-rust.exe> installer\setup.iss
#ifndef Exe
  #define Exe "..\target\release\utube-rust.exe"
#endif
#ifndef Out
  #define Out "..\dist"
#endif
#define Ver GetVersionNumbersString(Exe)
#define Ver Copy(Ver, 1, RPos(".", Ver) - 1)

[Setup]
#ifdef Test
AppId=UTubeRustSetupTest
AppName=UTube Rust Setup Test
#else
AppId={{6E0F6C0B-6C1B-4B7E-9E0D-3F5B1C7A52D4}
AppName=UTube Rust
; App đang mở thì nhắc đóng trước khi cài hoặc gỡ
AppMutex=UTubeRust-single
#endif
AppVersion={#Ver}
AppVerName=UTube Rust {#Ver}
AppPublisher=davik30062005
AppPublisherURL=https://github.com/davik30062005/utube-rust
VersionInfoVersion={#Ver}
; Cài cho riêng người dùng: thư mục phải ghi được vì app lưu thư viện và tải yt-dlp vào đó
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\UTubeRust
DisableProgramGroupPage=yes
DisableDirPage=auto
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
UninstallDisplayIcon={app}\utube-rust.exe
OutputDir={#Out}
OutputBaseFilename=UTubeRust-Setup-{#Ver}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ShowLanguageDialog=no

[Languages]
Name: "vi"; MessagesFile: "compiler:Default.isl,vi.isl"

[Tasks]
Name: "desktop"; Description: "Tạo biểu tượng ngoài màn hình"

[Files]
Source: "{#Exe}"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
#ifndef Test
Name: "{userprograms}\UTube Rust"; Filename: "{app}\utube-rust.exe"
Name: "{userdesktop}\UTube Rust"; Filename: "{app}\utube-rust.exe"; Tasks: desktop
#endif

[Run]
Filename: "{app}\utube-rust.exe"; Description: "Mở UTube Rust"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: files; Name: "{app}\yt-dlp.exe"
Type: files; Name: "{app}\deno.exe"
Type: files; Name: "{app}\library.json.tmp"

[Code]
procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if (Step = usPostUninstall) and FileExists(ExpandConstant('{app}\library.json')) and not UninstallSilent then
    if MsgBox('Xoá luôn thư viện nhạc (playlist, lịch sử nghe, cài đặt)?' + #13#10#13#10 + 'Chọn "Không" để giữ lại cho lần cài sau.', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
    begin
      DeleteFile(ExpandConstant('{app}\library.json'));
      RemoveDir(ExpandConstant('{app}'));
    end;
end;
