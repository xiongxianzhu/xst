// Only edit the raw per-user value. The process PATH also contains machine entries.
function RegGetValue(Key: Integer; Subkey, Name: String; Flags: Cardinal;
  var Kind: Cardinal; Data, Size: Integer): Integer;
  external 'RegGetValueW@advapi32.dll stdcall';
function ExpandEnvironmentStrings(Source, Dest: String; Size: Cardinal): Cardinal;
  external 'ExpandEnvironmentStringsW@kernel32.dll stdcall';

function ReadPath(var Kind: Cardinal): String;
var
  Status: Integer;
begin
  // RRF_NOEXPAND | RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ
  Status := RegGetValue(HKCU, EnvironmentKey, 'Path', $10000006, Kind, 0, 0);
  if Status = 2 then begin
    Kind := 2;
    Result := '';
  end else if (Status <> 0) or not RegQueryStringValue(HKCU, EnvironmentKey, 'Path', Result) then
    RaiseException('Cannot read HKCU\' + EnvironmentKey + '\Path');
end;

procedure WritePath(Kind: Cardinal; Value: String);
var
  Ok: Boolean;
begin
  if Value = '' then Ok := RegDeleteValue(HKCU, EnvironmentKey, 'Path')
  else if Kind = 1 then Ok := RegWriteStringValue(HKCU, EnvironmentKey, 'Path', Value)
  else Ok := RegWriteExpandStringValue(HKCU, EnvironmentKey, 'Path', Value);
  if not Ok then RaiseException('Cannot update HKCU\' + EnvironmentKey + '\Path');
end;

function PathDirectory(Entry: String; Kind: Cardinal): String;
var
  Expanded: String;
  Count: Cardinal;
begin
  Result := RemoveQuotes(Trim(Entry));
  if (Kind = 2) and (Pos('%', Result) > 0) then begin
    SetLength(Expanded, 32768);
    Count := ExpandEnvironmentStrings(Result, Expanded, Length(Expanded));
    if (Count > 0) and (Count <= 32768) then Result := Copy(Expanded, 1, Count - 1);
  end;
  Result := RemoveBackslashUnlessRoot(Result);
end;

// Return the original spelling and leave unrelated entries byte-for-byte intact.
function TakeEntry(var Value: String; Directory: String; Kind: Cardinal): String;
var
  I, First: Integer;
  Quoted: Boolean;
  Entry: String;
begin
  Result := '';
  First := 1;
  Quoted := False;
  for I := 1 to Length(Value) + 1 do begin
    if I <= Length(Value) then begin
      if Value[I] = '"' then Quoted := not Quoted;
      if Quoted or (Value[I] <> ';') then Continue;
    end;
    Entry := Copy(Value, First, I - First);
    if CompareText(PathDirectory(Entry, Kind), Directory) = 0 then begin
      Result := Entry;
      if First = 1 then Delete(Value, 1, I)
      else Delete(Value, First - 1, I - First + 1);
      Exit;
    end;
    First := I + 1;
  end;
end;

procedure InstallPath;
var
  Kind: Cardinal;
  App, Owned, Value, Entry, Original: String;
begin
  App := ExpandConstant('{app}');
  Value := ReadPath(Kind);
  Original := Value;
  if RegQueryStringValue(HKCU, InstallerKey, 'InstalledPath', Owned) and
     (CompareText(Owned, App) <> 0) then TakeEntry(Value, Owned, Kind);
  Entry := TakeEntry(Value, App, Kind);
  if Entry = '' then begin
    Entry := App;
    if Pos(';', App) > 0 then Entry := '"' + App + '"';
    Owned := App;
  end;
  if Value <> '' then Entry := Entry + ';' + Value;
  if Original <> Entry then WritePath(Kind, Entry);
  // Never claim a directory already on PATH before the first install.
  if CompareText(Owned, App) = 0 then begin
    if not RegWriteStringValue(HKCU, InstallerKey, 'InstalledPath', App) then
      RaiseException('Cannot record xst installation path');
  end else RegDeleteValue(HKCU, InstallerKey, 'InstalledPath');
end;

procedure UninstallPath;
var
  Kind: Cardinal;
  Owned, Value: String;
begin
  if not RegQueryStringValue(HKCU, InstallerKey, 'InstalledPath', Owned) or
     (CompareText(Owned, ExpandConstant('{app}')) <> 0) then Exit;
  Value := ReadPath(Kind);
  if TakeEntry(Value, Owned, Kind) <> '' then WritePath(Kind, Value);
  RegDeleteValue(HKCU, InstallerKey, 'InstalledPath');
  RegDeleteKeyIfEmpty(HKCU, InstallerKey);
end;
