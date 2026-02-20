unit UAlsaBackend;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Process, StrUtils;

type
  TControlKind = (ckVolume, ckBoolean, ckEnum, ckUnknown);

  TAlsaMixerControl = record
    CtrlName  : string;
    Kind      : TControlKind;
    NumID     : Integer;
    MinVal    : Int64;
    MaxVal    : Int64;
    CurVal    : Int64;
    Percent   : Integer;
    BoolVal   : Boolean;
    EnumVal   : string;
    EnumItems : TStringList;
    Muted     : Boolean;
    Readable  : Boolean;
    Writable  : Boolean;
    RawLine   : string;
  end;
  PAlsaMixerControl = ^TAlsaMixerControl;

  TScarlettCard = record
    Index      : Integer;
    Name       : string;
    LongName   : string;
    Generation : Integer;  { 1, 2, 3, 4 or 0=unknown }
    Found      : Boolean;
  end;

  { TAlsaBackend }
  TAlsaBackend = class
  private
    FCard     : TScarlettCard;
    FControls : TList;
    function  ExecCmd(const Cmd: string): string;
    function  ParseControlBlock(const Block: string): TAlsaMixerControl;
    procedure ClearControls;
    function  GetControl(Index: Integer): TAlsaMixerControl;
    function  GetControlCount: Integer;
  public
    constructor Create;
    destructor  Destroy; override;

    function  DetectCard: Boolean;
    procedure ScanControls;
    procedure RefreshControl(Index: Integer);
    procedure RefreshAll;

    { Setters }
    procedure SetVolume(Index: Integer; Percent: Integer);
    procedure SetVolumeRaw(Index: Integer; Value: Int64);
    procedure SetBoolean(Index: Integer; Value: Boolean);
    procedure SetEnum(Index: Integer; const Value: string);
    procedure ToggleMute(Index: Integer);

    property  Card: TScarlettCard read FCard;
    property  Controls[Index: Integer]: TAlsaMixerControl read GetControl;
    property  ControlCount: Integer read GetControlCount;
  end;

implementation

{ -------------------------------------------------------------------------- }
{ TAlsaBackend                                                                }
{ -------------------------------------------------------------------------- }

constructor TAlsaBackend.Create;
begin
  inherited Create;
  FControls := TList.Create;
  FCard.Found := False;
  FCard.Index := -1;
  FCard.Generation := 0;
end;

destructor TAlsaBackend.Destroy;
begin
  ClearControls;
  FControls.Free;
  inherited Destroy;
end;

procedure TAlsaBackend.ClearControls;
var
  I : Integer;
  P : PAlsaMixerControl;
begin
  for I := 0 to FControls.Count - 1 do
  begin
    P := PAlsaMixerControl(FControls[I]);
    if Assigned(P^.EnumItems) then
      P^.EnumItems.Free;
    Dispose(P);
  end;
  FControls.Clear;
end;

function TAlsaBackend.GetControl(Index: Integer): TAlsaMixerControl;
begin
  Result := PAlsaMixerControl(FControls[Index])^;
end;

function TAlsaBackend.GetControlCount: Integer;
begin
  Result := FControls.Count;
end;

function TAlsaBackend.ExecCmd(const Cmd: string): string;
var
  P   : TProcess;
  Buf : array[0..4095] of Byte;
  N   : LongInt;
  SS  : TStringStream;
begin
  Result := '';
  FillChar(Buf, SizeOf(Buf), 0);
  SS := TStringStream.Create('');
  try
    P := TProcess.Create(nil);
    try
      P.Executable := '/bin/sh';
      P.Parameters.Add('-c');
      P.Parameters.Add(Cmd);
      P.Options := [poUsePipes, poStderrToOutPut];
      P.Execute;
      repeat
        N := P.Output.Read(Buf, SizeOf(Buf));
        if N > 0 then
          SS.Write(Buf, N);
      until N = 0;
      P.WaitOnExit;
      Result := SS.DataString;
    finally
      P.Free;
    end;
  finally
    SS.Free;
  end;
end;

function TAlsaBackend.DetectCard: Boolean;
{ Scan aplay -l output for a Scarlett Solo card }
var
  Output, Line, S : string;
  Lines : TStringList;
  I, CardIdx, P1, P2 : Integer;
begin
  FCard.Found := False;
  FCard.Index := -1;
  Result := False;

  Output := ExecCmd('aplay -l 2>/dev/null');
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Lines[I];
      { Look for any Scarlett device }
      if Pos('Scarlett', Line) > 0 then
      begin
        { Extract card number }
        S := Trim(Copy(Line, Pos('card ', Line) + 5, 10));
        CardIdx := StrToIntDef(Copy(S, 1, Pos(':', S) - 1), -1);
        if CardIdx >= 0 then
        begin
          FCard.Index := CardIdx;
          FCard.Found := True;

          { Extract model name from [brackets] in aplay line }
          { e.g. "card 1: Gen [Scarlett 2i2 4th Gen], device 0: ..." }
          P1 := Pos('[', Line);
          P2 := Pos(']', Line);
          if (P1 > 0) and (P2 > P1) then
            FCard.Name := Copy(Line, P1 + 1, P2 - P1 - 1)
          else
            FCard.Name := 'Scarlett';

          { Read LongName from /proc if available }
          FCard.LongName := FCard.Name;
          S := Trim(ExecCmd(
            Format('cat /proc/asound/card%d/longname 2>/dev/null', [CardIdx])));
          if S <> '' then
            FCard.LongName := S;

          { Determine generation from aplay line or parsed name }
          if (Pos('4th Gen', Line) > 0) or (Pos('4th Gen', FCard.Name) > 0) then
            FCard.Generation := 4
          else if (Pos('3rd Gen', Line) > 0) or (Pos('3rd Gen', FCard.Name) > 0) then
            FCard.Generation := 3
          else if (Pos('2nd Gen', Line) > 0) or (Pos('2nd Gen', FCard.Name) > 0) then
            FCard.Generation := 2
          else
            FCard.Generation := 0;

          Result := True;
          Exit;
        end;
      end;
    end;
  finally
    Lines.Free;
  end;
end;

function TAlsaBackend.ParseControlBlock(const Block: string): TAlsaMixerControl;
{ Parse one control block from amixer contents output }
var
  Lines : TStringList;
  Line, S, ValStr : string;
  I, P1, P2 : Integer;
begin
  Result.CtrlName := '';
  Result.Kind := ckUnknown;
  Result.NumID := -1;
  Result.MinVal := 0;
  Result.MaxVal := 100;
  Result.CurVal := 0;
  Result.Percent := 0;
  Result.BoolVal := False;
  Result.EnumVal := '';
  Result.EnumItems := nil;
  Result.Muted := False;
  Result.Readable := True;
  Result.Writable := True;
  Result.RawLine := Block;

  Lines := TStringList.Create;
  try
    Lines.Text := Block;
    if Lines.Count = 0 then Exit;

    { First line: numid=N,iface=MIXER,name='Control Name' }
    Line := Lines[0];

    { Extract numid }
    P1 := Pos('numid=', Line);
    if P1 > 0 then
    begin
      S := Copy(Line, P1 + 6, 20);
      P2 := Pos(',', S);
      if P2 > 0 then
        S := Copy(S, 1, P2 - 1);
      Result.NumID := StrToIntDef(Trim(S), -1);
    end;

    { Extract name }
    P1 := Pos('name=''', Line);
    if P1 > 0 then
    begin
      S := Copy(Line, P1 + 6, Length(Line));
      P2 := Pos('''', S);
      if P2 > 0 then
        Result.CtrlName := Copy(S, 1, P2 - 1);
    end;

    { Scan remaining lines for type/values }
    for I := 1 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[I]);

      { Detect type }
      if Pos('; type=INTEGER', Line) > 0 then
        Result.Kind := ckVolume
      else if Pos('; type=BOOLEAN', Line) > 0 then
        Result.Kind := ckBoolean
      else if Pos('; type=ENUMERATED', Line) > 0 then
        Result.Kind := ckEnum;

      { Access — extract the access field value only }
      P1 := Pos(',access=', Line);
      if P1 > 0 then
      begin
        S := Copy(Line, P1 + 8, 10);  { e.g. 'rw------,' or 'r-------,' }
        P2 := Pos(',', S);
        if P2 > 0 then S := Copy(S, 1, P2 - 1);
        Result.Readable := (Length(S) >= 1) and (S[1] = 'r');
        Result.Writable := (Length(S) >= 2) and (S[2] = 'w');
      end;

      { Min/Max for INTEGER — only on the type definition line }
      if (Pos('; type=', Line) > 0) and (Pos(',min=', Line) > 0) then
      begin
        P1 := Pos(',min=', Line);
        S := Copy(Line, P1 + 5, 30);
        P2 := Pos(',', S);
        if P2 > 0 then
          S := Copy(S, 1, P2 - 1);
        Result.MinVal := StrToInt64Def(Trim(S), 0);
      end;
      if (Pos('; type=', Line) > 0) and (Pos(',max=', Line) > 0) then
      begin
        P1 := Pos(',max=', Line);
        S := Copy(Line, P1 + 5, 30);
        P2 := Pos(',', S);
        if P2 = 0 then
          P2 := Length(S) + 1;
        S := Copy(S, 1, P2 - 1);
        Result.MaxVal := StrToInt64Def(Trim(S), 100);
      end;

      { Current values line: starts with ': values=' }
      if Pos(': values=', Line) > 0 then
      begin
        ValStr := Copy(Line, Pos(': values=', Line) + 9, Length(Line));
        ValStr := Trim(ValStr);

        case Result.Kind of
          ckVolume:
            begin
              { Could be comma-separated for stereo: take first value }
              P2 := Pos(',', ValStr);
              if P2 > 0 then
                S := Copy(ValStr, 1, P2 - 1)
              else
                S := ValStr;
              Result.CurVal := StrToInt64Def(Trim(S), 0);
              if Result.MaxVal > Result.MinVal then
                Result.Percent := Round(
                  (Result.CurVal - Result.MinVal) * 100 /
                  (Result.MaxVal - Result.MinVal))
              else
                Result.Percent := 0;
            end;
          ckBoolean:
            begin
              Result.BoolVal := (Trim(ValStr) = 'on') or (Trim(ValStr) = '1');
              if Result.BoolVal then
                Result.CurVal := 1
              else
                Result.CurVal := 0;
            end;
          ckEnum:
            begin
              { Enum values look like a number index }
              Result.CurVal := StrToInt64Def(Trim(ValStr), 0);
            end;
        end;
      end;

      { Enum items: lines like ; Item #0 'Off' }
      if Pos('; Item #', Line) > 0 then
      begin
        if Result.EnumItems = nil then
          Result.EnumItems := TStringList.Create;
        P1 := Pos('''', Line);
        if P1 > 0 then
        begin
          S := Copy(Line, P1 + 1, Length(Line));
          P2 := Pos('''', S);
          if P2 > 0 then
            S := Copy(S, 1, P2 - 1);
          Result.EnumItems.Add(S);
        end;
      end;
    end;

    { Resolve enum current value to string }
    if (Result.Kind = ckEnum) and Assigned(Result.EnumItems) and
       (Result.CurVal >= 0) and (Result.CurVal < Result.EnumItems.Count) then
      Result.EnumVal := Result.EnumItems[Result.CurVal];

  finally
    Lines.Free;
  end;
end;

procedure TAlsaBackend.ScanControls;
{ Read all mixer controls from the card }
var
  Output, Block : string;
  Blocks : TStringList;
  I : Integer;
  Ctrl : TAlsaMixerControl;
  P : PAlsaMixerControl;
begin
  ClearControls;
  if not FCard.Found then Exit;

  Output := ExecCmd(Format('amixer -c %d contents 2>/dev/null', [FCard.Index]));
  if Output = '' then Exit;

  { Split by 'numid=' — each control starts with this }
  Blocks := TStringList.Create;
  try
    { Add a sentinel to make splitting easier }
    Output := StringReplace(Output, 'numid=', #1 + 'numid=', [rfReplaceAll]);
    Blocks.StrictDelimiter := True;
    Blocks.Delimiter := #1;
    Blocks.DelimitedText := Output;

    for I := 0 to Blocks.Count - 1 do
    begin
      Block := Trim(Blocks[I]);
      if Block = '' then Continue;
      if Pos('numid=', Block) = 0 then Continue;

      Ctrl := ParseControlBlock(Block);
      if (Ctrl.CtrlName <> '') and (Ctrl.Kind <> ckUnknown) then
      begin
        New(P);
        P^ := Ctrl;
        { Move EnumItems ownership }
        if Assigned(Ctrl.EnumItems) then
        begin
          P^.EnumItems := TStringList.Create;
          P^.EnumItems.Assign(Ctrl.EnumItems);
          Ctrl.EnumItems.Free;
        end;
        FControls.Add(P);
      end
      else
      begin
        { Free enum items if we're discarding this control }
        if Assigned(Ctrl.EnumItems) then
          Ctrl.EnumItems.Free;
      end;
    end;
  finally
    Blocks.Free;
  end;
end;

procedure TAlsaBackend.RefreshControl(Index: Integer);
var
  P : PAlsaMixerControl;
  Output, Block : string;
begin
  if (Index < 0) or (Index >= FControls.Count) then Exit;
  P := PAlsaMixerControl(FControls[Index]);

  Output := ExecCmd(Format('amixer -c %d cget numid=%d 2>/dev/null',
    [FCard.Index, P^.NumID]));
  if Output = '' then Exit;

  { Parse the fresh block }
  Block := Output;
  if Assigned(P^.EnumItems) then
    FreeAndNil(P^.EnumItems);

  { Reparse }
  P^ := ParseControlBlock(Block);
end;

procedure TAlsaBackend.RefreshAll;
{ Re-read all controls in a single amixer call }
var
  Output, Block : string;
  Blocks : TStringList;
  I, J, NumID, P1, P2 : Integer;
  Fresh : TAlsaMixerControl;
  P : PAlsaMixerControl;
  S : string;
begin
  if not FCard.Found then Exit;

  Output := ExecCmd(Format('amixer -c %d contents 2>/dev/null', [FCard.Index]));
  if Output = '' then Exit;

  Blocks := TStringList.Create;
  try
    Output := StringReplace(Output, 'numid=', #1 + 'numid=', [rfReplaceAll]);
    Blocks.StrictDelimiter := True;
    Blocks.Delimiter := #1;
    Blocks.DelimitedText := Output;

    for I := 0 to Blocks.Count - 1 do
    begin
      Block := Trim(Blocks[I]);
      if (Block = '') or (Pos('numid=', Block) = 0) then Continue;

      { Extract numid from block }
      P1 := Pos('numid=', Block);
      S := Copy(Block, P1 + 6, 10);
      P2 := Pos(',', S);
      if P2 > 0 then S := Copy(S, 1, P2 - 1);
      NumID := StrToIntDef(Trim(S), -1);
      if NumID < 0 then Continue;

      { Find matching existing control }
      for J := 0 to FControls.Count - 1 do
      begin
        P := PAlsaMixerControl(FControls[J]);
        if P^.NumID = NumID then
        begin
          Fresh := ParseControlBlock(Block);
          if Assigned(P^.EnumItems) then
            FreeAndNil(P^.EnumItems);
          P^ := Fresh;
          Break;
        end;
      end;
    end;
  finally
    Blocks.Free;
  end;
end;

procedure TAlsaBackend.SetVolume(Index: Integer; Percent: Integer);
var
  P : PAlsaMixerControl;
  NewVal : Int64;
begin
  if (Index < 0) or (Index >= FControls.Count) then Exit;
  P := PAlsaMixerControl(FControls[Index]);
  if P^.Kind <> ckVolume then Exit;
  if not P^.Writable then Exit;

  if Percent < 0 then Percent := 0;
  if Percent > 100 then Percent := 100;

  NewVal := P^.MinVal + Round((P^.MaxVal - P^.MinVal) * Percent / 100);
  ExecCmd(Format('amixer -c %d cset numid=%d %d 2>/dev/null',
    [FCard.Index, P^.NumID, NewVal]));
  RefreshControl(Index);
end;

procedure TAlsaBackend.SetVolumeRaw(Index: Integer; Value: Int64);
var
  P : PAlsaMixerControl;
begin
  if (Index < 0) or (Index >= FControls.Count) then Exit;
  P := PAlsaMixerControl(FControls[Index]);
  if P^.Kind <> ckVolume then Exit;
  if not P^.Writable then Exit;

  if Value < P^.MinVal then Value := P^.MinVal;
  if Value > P^.MaxVal then Value := P^.MaxVal;

  ExecCmd(Format('amixer -c %d cset numid=%d %d 2>/dev/null',
    [FCard.Index, P^.NumID, Value]));
  RefreshControl(Index);
end;

procedure TAlsaBackend.SetBoolean(Index: Integer; Value: Boolean);
var
  P : PAlsaMixerControl;
  S : string;
begin
  if (Index < 0) or (Index >= FControls.Count) then Exit;
  P := PAlsaMixerControl(FControls[Index]);
  if P^.Kind <> ckBoolean then Exit;
  if not P^.Writable then Exit;

  if Value then S := 'on' else S := 'off';
  ExecCmd(Format('amixer -c %d cset numid=%d %s 2>/dev/null',
    [FCard.Index, P^.NumID, S]));
  RefreshControl(Index);
end;

procedure TAlsaBackend.SetEnum(Index: Integer; const Value: string);
var
  P : PAlsaMixerControl;
  Idx : Integer;
begin
  if (Index < 0) or (Index >= FControls.Count) then Exit;
  P := PAlsaMixerControl(FControls[Index]);
  if P^.Kind <> ckEnum then Exit;
  if not P^.Writable then Exit;
  if not Assigned(P^.EnumItems) then Exit;

  Idx := P^.EnumItems.IndexOf(Value);
  if Idx < 0 then Exit;

  ExecCmd(Format('amixer -c %d cset numid=%d %d 2>/dev/null',
    [FCard.Index, P^.NumID, Idx]));
  RefreshControl(Index);
end;

procedure TAlsaBackend.ToggleMute(Index: Integer);
var
  P : PAlsaMixerControl;
begin
  if (Index < 0) or (Index >= FControls.Count) then Exit;
  P := PAlsaMixerControl(FControls[Index]);
  { For volumes, set to min to mute, restore to toggle }
  if P^.Kind = ckVolume then
  begin
    if P^.CurVal > P^.MinVal then
    begin
      P^.Muted := True;
      SetVolumeRaw(Index, P^.MinVal);
    end
    else
    begin
      P^.Muted := False;
      SetVolumeRaw(Index, P^.MaxVal div 2);  { Restore to 50% }
    end;
  end
  else if P^.Kind = ckBoolean then
    SetBoolean(Index, not P^.BoolVal);
end;

end.
