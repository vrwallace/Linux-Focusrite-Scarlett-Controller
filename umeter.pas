unit UMeter;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Process, Math;

const
  METER_MAX_CHANNELS = 12;
  METER_HW_MAX       = 4095;
  DB_GREEN_MAX  = -12.0;
  DB_YELLOW_MAX = -3.0;

type
  TMeterLevels = record
    NumChannels: Integer;
    Peak: array[0..METER_MAX_CHANNELS-1] of Double;
    PeakdB: array[0..METER_MAX_CHANNELS-1] of Double;
    Clipping: array[0..METER_MAX_CHANNELS-1] of Boolean;
    Active: Boolean;
  end;

  TMeterThread = class(TThread)
  private
    FCardIndex : Integer;
    FLevels    : TMeterLevels;
    FLock      : TRTLCriticalSection;
    FRunning   : Boolean;
    FErrorMsg  : string;
    FHasHWMeter: Boolean;
    FMeterNumID: Integer;
    FFallbackSource: string;
    FFallbackCh: Integer;
    procedure DetectHWMeter;
    procedure RunHWMeter;
    procedure RunPARecordMeter;
  public
    constructor Create(ACardIndex: Integer);
    destructor Destroy; override;
    procedure Execute; override;
    procedure Stop;
    function GetLevels: TMeterLevels;
    property Running: Boolean read FRunning;
    property ErrorMsg: string read FErrorMsg;
    property HasHWMeter: Boolean read FHasHWMeter;
    property FallbackChannels: Integer read FFallbackCh;
  end;

procedure DetectScarlettSource(out ASourceName: string; out AChannels: Integer);
function AmplitudeToDb(A: Double): Double;
function DbToMeterPos(dB: Double): Double;

implementation

function AmplitudeToDb(A: Double): Double;
begin
  if A < 0.00001 then Result := -100.0
  else Result := 20.0 * Log10(A);
end;

function DbToMeterPos(dB: Double): Double;
begin
  if dB <= -60.0 then Result := 0.0
  else if dB >= 0.0 then Result := 1.0
  else Result := (dB + 60.0) / 60.0;
end;

procedure DetectScarlettSource(out ASourceName: string; out AChannels: Integer);
var
  P: TProcess;
  Output, Line: string;
  Lines: TStringList;
  I, ChPos: Integer;
  Parts: TStringArray;
begin
  ASourceName := '';
  AChannels := 2;
  P := TProcess.Create(nil);
  try
    P.Executable := '/usr/bin/pactl';
    P.Parameters.Add('list');
    P.Parameters.Add('sources');
    P.Parameters.Add('short');
    P.Options := [poUsePipes, poWaitOnExit];
    P.Execute;
    SetLength(Output, P.Output.NumBytesAvailable);
    if Length(Output) > 0 then
      P.Output.Read(Output[1], Length(Output));
  finally
    P.Free;
  end;
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Lines[I];
      if (Pos('carlett', Line) > 0) or (Pos('ocusrite', Line) > 0) then
      begin
        if Pos('.monitor', Line) > 0 then Continue;
        if Pos('alsa_input', Line) = 0 then Continue;
        Parts := Line.Split([#9]);
        if Length(Parts) >= 2 then
          ASourceName := Trim(Parts[1]);
        ChPos := Pos('ch ', Line);
        if (ChPos > 1) and (Line[ChPos - 1] in ['1'..'9']) then
        begin
          AChannels := Ord(Line[ChPos - 1]) - Ord('0');
          if AChannels < 2 then AChannels := 2;
          if AChannels > 4 then AChannels := 4;
        end;
        Break;
      end;
    end;
  finally
    Lines.Free;
  end;
end;

constructor TMeterThread.Create(ACardIndex: Integer);
var
  I: Integer;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FCardIndex := ACardIndex;
  FRunning := False;
  FErrorMsg := '';
  FHasHWMeter := False;
  FMeterNumID := -1;
  FFallbackSource := '';
  FFallbackCh := 2;
  InitCriticalSection(FLock);
  for I := 0 to METER_MAX_CHANNELS - 1 do
  begin
    FLevels.Peak[I] := 0;
    FLevels.PeakdB[I] := -100;
    FLevels.Clipping[I] := False;
  end;
  FLevels.NumChannels := 0;
  FLevels.Active := False;
end;

destructor TMeterThread.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited;
end;

procedure TMeterThread.Stop;
begin
  FRunning := False;
  Terminate;
end;

function TMeterThread.GetLevels: TMeterLevels;
begin
  EnterCriticalSection(FLock);
  try Result := FLevels;
  finally LeaveCriticalSection(FLock); end;
end;

procedure TMeterThread.DetectHWMeter;
var
  P: TProcess;
  Output, Line: string;
  Lines: TStringList;
  I, NumPos, CommaPos: Integer;
begin
  P := TProcess.Create(nil);
  try
    P.Executable := '/usr/bin/amixer';
    P.Parameters.Add('-c');
    P.Parameters.Add(IntToStr(FCardIndex));
    P.Parameters.Add('contents');
    P.Options := [poUsePipes, poWaitOnExit];
    P.Execute;
    SetLength(Output, P.Output.NumBytesAvailable);
    if Length(Output) > 0 then
      P.Output.Read(Output[1], Length(Output));
  finally
    P.Free;
  end;
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Lines[I];
      if Pos('Level Meter', Line) > 0 then
      begin
        NumPos := Pos('numid=', Line);
        if NumPos > 0 then
        begin
          Line := Copy(Line, NumPos + 6, Length(Line));
          CommaPos := Pos(',', Line);
          if CommaPos > 0 then
          begin
            FMeterNumID := StrToIntDef(Copy(Line, 1, CommaPos - 1), -1);
            FHasHWMeter := (FMeterNumID > 0);
          end;
        end;
        Break;
      end;
    end;
  finally
    Lines.Free;
  end;
end;

procedure TMeterThread.Execute;
begin
  FRunning := True;
  DetectHWMeter;
  if FHasHWMeter then
    RunHWMeter
  else
  begin
    { Fallback for Gen 3 and devices without HW meter }
    DetectScarlettSource(FFallbackSource, FFallbackCh);
    if FFallbackSource = '' then
    begin
      FErrorMsg := 'No HW meter and no PulseAudio source found';
      FRunning := False;
      Exit;
    end;
    RunPARecordMeter;
  end;
end;

procedure TMeterThread.RunHWMeter;
var
  P: TProcess;
  Output, ValStr: string;
  ValStart, I, NumCh: Integer;
  Vals: TStringArray;
  RawVal: Integer;
  PeakF: Double;
begin
  while (not Terminated) and FRunning do
  begin
    P := TProcess.Create(nil);
    try
      P.Executable := '/usr/bin/amixer';
      P.Parameters.Add('-c');
      P.Parameters.Add(IntToStr(FCardIndex));
      P.Parameters.Add('cget');
      P.Parameters.Add('numid=' + IntToStr(FMeterNumID));
      P.Options := [poUsePipes, poWaitOnExit];
      try
        P.Execute;
      except
        FErrorMsg := 'Failed to read Level Meter';
        FRunning := False;
        Exit;
      end;
      SetLength(Output, P.Output.NumBytesAvailable);
      if Length(Output) > 0 then
        P.Output.Read(Output[1], Length(Output));
    finally
      P.Free;
    end;

    ValStart := Pos(': values=', Output);
    if ValStart > 0 then
    begin
      ValStr := Trim(Copy(Output, ValStart + 9, Length(Output)));
      Vals := ValStr.Split([',']);
      NumCh := Length(Vals);
      if NumCh > METER_MAX_CHANNELS then NumCh := METER_MAX_CHANNELS;

      EnterCriticalSection(FLock);
      try
        FLevels.Active := True;
        FLevels.NumChannels := NumCh;
        for I := 0 to NumCh - 1 do
        begin
          RawVal := StrToIntDef(Trim(Vals[I]), 0);
          PeakF := RawVal / METER_HW_MAX;
          if PeakF > FLevels.Peak[I] then
            FLevels.Peak[I] := PeakF
          else
            FLevels.Peak[I] := FLevels.Peak[I] * 0.80 + PeakF * 0.20;
          FLevels.PeakdB[I] := AmplitudeToDb(FLevels.Peak[I]);
          FLevels.Clipping[I] := RawVal >= (METER_HW_MAX - 10);
        end;
      finally
        LeaveCriticalSection(FLock);
      end;
    end;

    Sleep(50);
  end;
end;

procedure TMeterThread.RunPARecordMeter;
var
  P: TProcess;
  Buf: array of Byte;
  Samples: PSmallInt;
  BytesRead, TotalRead, ChunkBytes: Integer;
  I, Ch, FrameCount: Integer;
  Peak: array[0..3] of Integer;
  PeakF: Double;
begin
  ChunkBytes := 2400 * FFallbackCh * 2;
  Buf := nil;
  SetLength(Buf, ChunkBytes);

  P := TProcess.Create(nil);
  try
    P.Executable := '/usr/bin/parecord';
    P.Parameters.Add('--device=' + FFallbackSource);
    P.Parameters.Add('--format=s16le');
    P.Parameters.Add('--channels=' + IntToStr(FFallbackCh));
    P.Parameters.Add('--rate=48000');
    P.Parameters.Add('--raw');
    P.Options := [poUsePipes];
    try P.Execute;
    except
      on E: Exception do
      begin FErrorMsg := 'parecord failed: ' + E.Message; FRunning := False; Exit; end;
    end;

    { Skip first chunk }
    TotalRead := 0;
    while (TotalRead < ChunkBytes) and (not Terminated) and FRunning do
    begin
      BytesRead := P.Output.Read(Buf[TotalRead], ChunkBytes - TotalRead);
      if BytesRead <= 0 then begin FRunning := False; Exit; end;
      TotalRead := TotalRead + BytesRead;
    end;

    while (not Terminated) and FRunning do
    begin
      TotalRead := 0;
      while (TotalRead < ChunkBytes) and (not Terminated) and FRunning do
      begin
        BytesRead := P.Output.Read(Buf[TotalRead], ChunkBytes - TotalRead);
        if BytesRead <= 0 then begin FRunning := False; Break; end;
        TotalRead := TotalRead + BytesRead;
      end;
      if TotalRead < ChunkBytes then Break;

      for Ch := 0 to FFallbackCh - 1 do Peak[Ch] := 0;
      Samples := PSmallInt(@Buf[0]);
      FrameCount := TotalRead div (FFallbackCh * 2);
      for I := 0 to FrameCount - 1 do
        for Ch := 0 to FFallbackCh - 1 do
          if Abs(Integer(Samples[I * FFallbackCh + Ch])) > Peak[Ch] then
            Peak[Ch] := Abs(Integer(Samples[I * FFallbackCh + Ch]));

      EnterCriticalSection(FLock);
      try
        FLevels.Active := True;
        FLevels.NumChannels := FFallbackCh;
        for Ch := 0 to FFallbackCh - 1 do
        begin
          PeakF := Peak[Ch] / 32768.0;
          if PeakF > FLevels.Peak[Ch] then
            FLevels.Peak[Ch] := PeakF
          else
            FLevels.Peak[Ch] := FLevels.Peak[Ch] * 0.82 + PeakF * 0.18;
          FLevels.PeakdB[Ch] := AmplitudeToDb(FLevels.Peak[Ch]);
          FLevels.Clipping[Ch] := Peak[Ch] >= 32760;
        end;
      finally
        LeaveCriticalSection(FLock);
      end;
    end;

  finally
    try if P.Running then P.Terminate(0); except end;
    try P.WaitOnExit; except end;
    P.Free;
    EnterCriticalSection(FLock);
    try FLevels.Active := False;
    finally LeaveCriticalSection(FLock); end;
    FRunning := False;
  end;
end;

end.
