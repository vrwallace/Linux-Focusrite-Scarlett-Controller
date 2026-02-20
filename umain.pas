unit UMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, ExtCtrls,
  StdCtrls, ComCtrls, Buttons, LCLType,
  UAlsaBackend, UMeter;

type
  TMainForm = class(TForm)
  private
    FBackend      : TAlsaBackend;
    FRefreshTimer : TTimer;
    FMeterTimer   : TTimer;
    FUpdating     : Boolean;
    FMeterThread  : TMeterThread;

    { Top banner }
    PnlTop        : TPanel;
    LblTitle      : TLabel;
    LblStatus     : TLabel;

    { Left panel }
    PnlLeft       : TPanel;
    PnlLeftBtns   : TPanel;
    SplLeft       : TSplitter;
    LblControls   : TLabel;
    TvControls    : TTreeView;
    BtnRescan     : TButton;
    BtnAbout      : TButton;
    BtnSavePreset : TButton;
    BtnLoadPreset : TButton;

    { Right panel }
    PnlRight      : TPanel;
    LblCtrlName   : TLabel;
    LblCtrlType   : TLabel;

    { Volume group }
    GrpVolume     : TGroupBox;
    TrkVolume     : TTrackBar;
    LblVolVal     : TLabel;
    BtnMute       : TButton;
    Btn25, Btn50, Btn75, Btn100 : TButton;

    { Boolean group }
    GrpBool       : TGroupBox;
    BtnOn, BtnOff : TButton;
    LblBoolState  : TLabel;

    { Enum group }
    GrpEnum       : TGroupBox;
    CmbEnum       : TComboBox;

    { Read-only group }
    GrpReadOnly   : TGroupBox;
    LblROValue    : TLabel;
    LblRONote     : TLabel;

    { Info group }
    GrpInfo       : TGroupBox;
    LblRange      : TLabel;
    LblRawVal     : TLabel;

    { Meters — up to 4 channels }
    GrpMeters     : TGroupBox;
    PbxMeter      : array[0..METER_MAX_CHANNELS-1] of TPaintBox;
    LblMeterCh    : array[0..METER_MAX_CHANNELS-1] of TLabel;
    LblDb         : array[0..METER_MAX_CHANNELS-1] of TLabel;
    LblClip       : array[0..METER_MAX_CHANNELS-1] of TLabel;
    LblMeterNote  : TLabel;
    BtnResetClip  : TButton;
    FClipHold     : array[0..METER_MAX_CHANNELS-1] of Boolean;
    FLastLevels   : TMeterLevels;
    FPeakHold     : array[0..METER_MAX_CHANNELS-1] of Double;
    FPeakHoldTick : array[0..METER_MAX_CHANNELS-1] of Integer;
    FMeterChCount : Integer;

    procedure BuildUI;
    procedure DoRescan;
    procedure RefreshList;
    procedure SyncToSelected;
    procedure HideAllGroups;
    function Sel: Integer;
    procedure SetStatus(const Msg: string; Err: Boolean = False);
    function IsReadOnly(const ACtrl: TAlsaMixerControl): Boolean;
    procedure AutoFitLeftPanel;

    procedure StartMeter;
    procedure StopMeter;
    procedure DrawMeter(APaintBox: TPaintBox; ALevel, APeakHold: Double; AClip: Boolean);

    procedure EvCreate(Sender: TObject);
    procedure EvClose(Sender: TObject; var CA: TCloseAction);
    procedure EvTreeSelect(Sender: TObject);
    procedure EvRescan(Sender: TObject);
    procedure EvVolumeChange(Sender: TObject);
    procedure EvMute(Sender: TObject);
    procedure EvPreset25(Sender: TObject);
    procedure EvPreset50(Sender: TObject);
    procedure EvPreset75(Sender: TObject);
    procedure EvPreset100(Sender: TObject);
    procedure EvBoolOn(Sender: TObject);
    procedure EvBoolOff(Sender: TObject);
    procedure EvEnumChange(Sender: TObject);
    procedure EvPollTimer(Sender: TObject);
    procedure EvMeterTimer(Sender: TObject);
    procedure EvMeterPaint(Sender: TObject);
    procedure EvResetClip(Sender: TObject);
    procedure EvSavePreset(Sender: TObject);
    procedure EvLoadPreset(Sender: TObject);
    procedure EvAboutClick(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  MainForm: TMainForm;

implementation

{$R *.lfm}

constructor TMainForm.Create(AOwner: TComponent);
begin
  inherited CreateNew(AOwner);
  OnCreate := @EvCreate;
end;

procedure TMainForm.EvCreate(Sender: TObject);
begin
  FBackend := TAlsaBackend.Create;
  FMeterThread := nil;
  FUpdating := False;
  FClipHold[0] := False;
  FClipHold[1] := False;
  FClipHold[2] := False;
  FClipHold[3] := False;
  FPeakHold[0] := 0;
  FPeakHold[1] := 0;
  FPeakHold[2] := 0;
  FPeakHold[3] := 0;
  FPeakHoldTick[0] := 0;
  FPeakHoldTick[1] := 0;
  FPeakHoldTick[2] := 0;
  FPeakHoldTick[3] := 0;
  FMeterChCount := 2;

  Caption := 'Scarlett Controller';
  Width := 780;
  Height := 640;
  Position := poScreenCenter;
  Color := RGBToColor(30, 30, 30);
  Constraints.MinWidth := 700;
  Constraints.MinHeight := 560;
  Font.Color := clWhite;
  Font.Size := 10;
  Font.Name := 'Sans';
  OnClose := @EvClose;

  BuildUI;

  FRefreshTimer := TTimer.Create(Self);
  FRefreshTimer.Interval := 3000;  { Poll hardware buttons (48V, Air, Inst) }
  FRefreshTimer.OnTimer := @EvPollTimer;
  FRefreshTimer.Enabled := False;

  FMeterTimer := TTimer.Create(Self);
  FMeterTimer.Interval := 33;
  FMeterTimer.OnTimer := @EvMeterTimer;
  FMeterTimer.Enabled := False;

  DoRescan;
end;

procedure TMainForm.EvClose(Sender: TObject; var CA: TCloseAction);
begin
  FRefreshTimer.Enabled := False;
  FMeterTimer.Enabled := False;
  StopMeter;
  FBackend.Free;
  FBackend := nil;
  CA := caFree;
end;

{ ===== Read-only detection ===== }

function TMainForm.IsReadOnly(const ACtrl: TAlsaMixerControl): Boolean;
var
  N: string;
begin
  { Not writable = always read-only }
  if not ACtrl.Writable then
  begin
    Result := True;
    Exit;
  end;

  { Known read-only by name even if ALSA says writable }
  N := LowerCase(ACtrl.CtrlName);
  Result := (Pos('firmware', N) > 0) or
            (Pos('channel map', N) > 0) or
            (Pos('channelmap', N) > 0) or
            (Pos('channel-map', N) > 0) or
            (Pos('serial', N) > 0) or
            (Pos('min firmware', N) > 0) or
            (Pos('codec', N) > 0) or
            (Pos('playback channel', N) > 0) or
            (Pos('capture channel', N) > 0) or
            (Pos('autogain status', N) > 0);
end;

{ ===== Build UI ===== }

procedure TMainForm.BuildUI;
var
  I, Y: Integer;
  SepLine: TShape;
begin
  { ── Top banner ── }
  PnlTop := TPanel.Create(Self);
  PnlTop.Parent := Self;
  PnlTop.Align := alTop;
  PnlTop.Height := 52;
  PnlTop.BevelOuter := bvNone;
  PnlTop.Color := RGBToColor(40, 40, 44);

  LblTitle := TLabel.Create(Self);
  LblTitle.Parent := PnlTop;
  LblTitle.Caption := 'SCARLETT';
  LblTitle.Font.Size := 16;
  LblTitle.Font.Style := [fsBold];
  LblTitle.Font.Color := RGBToColor(220, 50, 40);
  LblTitle.Left := 14;
  LblTitle.Top := 4;

  LblStatus := TLabel.Create(Self);
  LblStatus.Parent := PnlTop;
  LblStatus.Caption := 'Detecting device...';
  LblStatus.Font.Size := 9;
  LblStatus.Font.Color := RGBToColor(160, 160, 160);
  LblStatus.Left := 14;
  LblStatus.Top := 30;
  LblStatus.AutoSize := True;

  SepLine := TShape.Create(Self);
  SepLine.Parent := Self;
  SepLine.Align := alTop;
  SepLine.Height := 3;
  SepLine.Brush.Color := RGBToColor(220, 50, 40);
  SepLine.Pen.Style := psClear;

  { ── Left panel ── }
  PnlLeft := TPanel.Create(Self);
  PnlLeft.Parent := Self;
  PnlLeft.Align := alLeft;
  PnlLeft.Width := 270;
  PnlLeft.BevelOuter := bvNone;
  PnlLeft.Color := RGBToColor(35, 35, 38);
  PnlLeft.BorderSpacing.Left := 8;
  PnlLeft.BorderSpacing.Top := 4;
  PnlLeft.BorderSpacing.Bottom := 8;
  PnlLeft.Constraints.MinWidth := 180;
  PnlLeft.Constraints.MaxWidth := 400;

  LblControls := TLabel.Create(Self);
  LblControls.Parent := PnlLeft;
  LblControls.Caption := 'Mixer Controls';
  LblControls.Font.Size := 11;
  LblControls.Font.Style := [fsBold];
  LblControls.Font.Color := RGBToColor(220, 60, 50);
  LblControls.Align := alTop;
  LblControls.BorderSpacing.Left := 4;
  LblControls.BorderSpacing.Top := 4;
  LblControls.BorderSpacing.Bottom := 2;

  { Owner-drawn listbox for proper selection colors }
  TvControls := TTreeView.Create(Self);
  TvControls.Parent := PnlLeft;
  TvControls.OnSelectionChanged := @EvTreeSelect;
  TvControls.Color := RGBToColor(42, 42, 46);
  TvControls.Font.Color := RGBToColor(210, 210, 210);
  TvControls.Font.Size := 9;
  TvControls.ReadOnly := True;
  TvControls.RightClickSelect := True;
  TvControls.ScrollBars := ssAutoBoth;
  TvControls.Options := TvControls.Options - [tvoThemedDraw] + [tvoShowRoot, tvoShowLines];
  TvControls.ExpandSignType := tvestPlusMinus;

  { ── Bottom button panel inside left panel ── }
  PnlLeftBtns := TPanel.Create(Self);
  PnlLeftBtns.Parent := PnlLeft;
  PnlLeftBtns.Align := alBottom;
  PnlLeftBtns.Height := 62;
  PnlLeftBtns.BevelOuter := bvNone;
  PnlLeftBtns.Color := PnlLeft.Color;

  { Now anchor tree to fill remaining space }
  TvControls.Align := alClient;

  BtnSavePreset := TButton.Create(Self);
  BtnSavePreset.Parent := PnlLeftBtns;
  BtnSavePreset.Caption := 'Save Preset';
  BtnSavePreset.Left := 4;
  BtnSavePreset.Top := 2;
  BtnSavePreset.Width := 130;
  BtnSavePreset.Height := 28;
  BtnSavePreset.OnClick := @EvSavePreset;

  BtnLoadPreset := TButton.Create(Self);
  BtnLoadPreset.Parent := PnlLeftBtns;
  BtnLoadPreset.Caption := 'Load Preset';
  BtnLoadPreset.Left := 140;
  BtnLoadPreset.Top := 2;
  BtnLoadPreset.Width := 120;
  BtnLoadPreset.Height := 28;
  BtnLoadPreset.OnClick := @EvLoadPreset;

  BtnRescan := TButton.Create(Self);
  BtnRescan.Parent := PnlLeftBtns;
  BtnRescan.Caption := '↻ Rescan';
  BtnRescan.Left := 4;
  BtnRescan.Top := 32;
  BtnRescan.Width := 130;
  BtnRescan.Height := 28;
  BtnRescan.OnClick := @EvRescan;

  BtnAbout := TButton.Create(Self);
  BtnAbout.Parent := PnlLeftBtns;
  BtnAbout.Caption := 'About';
  BtnAbout.Left := 140;
  BtnAbout.Top := 32;
  BtnAbout.Width := 120;
  BtnAbout.Height := 28;
  BtnAbout.OnClick := @EvAboutClick;

  { ── Splitter (drag to resize left panel) ── }
  SplLeft := TSplitter.Create(Self);
  SplLeft.Parent := Self;
  SplLeft.Left := PnlLeft.Width + 1;
  SplLeft.Width := 5;
  SplLeft.Color := RGBToColor(55, 55, 58);
  SplLeft.MinSize := 180;
  SplLeft.Beveled := False;

  { ── Right panel ── }
  PnlRight := TPanel.Create(Self);
  PnlRight.Parent := Self;
  PnlRight.Align := alClient;
  PnlRight.BevelOuter := bvNone;
  PnlRight.Color := RGBToColor(30, 30, 30);
  PnlRight.BorderSpacing.Around := 12;

  LblCtrlName := TLabel.Create(Self);
  LblCtrlName.Parent := PnlRight;
  LblCtrlName.Caption := 'Select a control';
  LblCtrlName.Font.Size := 14;
  LblCtrlName.Font.Style := [fsBold];
  LblCtrlName.Font.Color := clWhite;
  LblCtrlName.Left := 8;
  LblCtrlName.Top := 4;
  LblCtrlName.AutoSize := False;
  LblCtrlName.Width := 430;
  LblCtrlName.Height := 22;
  LblCtrlName.Anchors := [akTop, akLeft, akRight];

  LblCtrlType := TLabel.Create(Self);
  LblCtrlType.Parent := PnlRight;
  LblCtrlType.Caption := '';
  LblCtrlType.Font.Size := 9;
  LblCtrlType.Font.Color := RGBToColor(140, 140, 140);
  LblCtrlType.Left := 8;
  LblCtrlType.Top := 30;

  Y := 54;

  { ── Volume group ── }
  GrpVolume := TGroupBox.Create(Self);
  GrpVolume.Parent := PnlRight;
  GrpVolume.Left := 8;  GrpVolume.Top := Y;
  GrpVolume.Width := 440; GrpVolume.Height := 150;
  GrpVolume.Anchors := [akTop, akLeft, akRight];
  GrpVolume.Caption := ' Level ';
  GrpVolume.Font.Color := clWhite;
  GrpVolume.ParentColor := False;
  GrpVolume.Color := clDefault;
  GrpVolume.Visible := False;

  TrkVolume := TTrackBar.Create(Self);
  TrkVolume.Parent := GrpVolume;
  TrkVolume.Left := 10;  TrkVolume.Top := 22;
  TrkVolume.Width := 320;
  TrkVolume.Min := 0;  TrkVolume.Max := 100;  TrkVolume.Position := 0;
  TrkVolume.TickStyle := tsNone;
  TrkVolume.OnChange := @EvVolumeChange;

  LblVolVal := TLabel.Create(Self);
  LblVolVal.Parent := GrpVolume;
  LblVolVal.Left := 360;  LblVolVal.Top := 30;
  LblVolVal.Anchors := [akTop, akRight];
  LblVolVal.Font.Size := 16;
  LblVolVal.Font.Style := [fsBold];
  LblVolVal.Font.Color := RGBToColor(80, 200, 100);
  LblVolVal.Caption := '0%';

  BtnMute := TButton.Create(Self);
  BtnMute.Parent := GrpVolume;
  BtnMute.Caption := 'Mute';
  BtnMute.Left := 10;  BtnMute.Top := 76;
  BtnMute.Width := 76;  BtnMute.Height := 32;
  BtnMute.OnClick := @EvMute;

  Btn25 := TButton.Create(Self);
  Btn25.Parent := GrpVolume;
  Btn25.Caption := '25%';
  Btn25.Left := 92;  Btn25.Top := 76;
  Btn25.Width := 72;  Btn25.Height := 32;
  Btn25.OnClick := @EvPreset25;

  Btn50 := TButton.Create(Self);
  Btn50.Parent := GrpVolume;
  Btn50.Caption := '50%';
  Btn50.Left := 170;  Btn50.Top := 76;
  Btn50.Width := 72;  Btn50.Height := 32;
  Btn50.OnClick := @EvPreset50;

  Btn75 := TButton.Create(Self);
  Btn75.Parent := GrpVolume;
  Btn75.Caption := '75%';
  Btn75.Left := 248;  Btn75.Top := 76;
  Btn75.Width := 72;  Btn75.Height := 32;
  Btn75.OnClick := @EvPreset75;

  Btn100 := TButton.Create(Self);
  Btn100.Parent := GrpVolume;
  Btn100.Caption := '100%';
  Btn100.Left := 326;  Btn100.Top := 76;
  Btn100.Width := 72;  Btn100.Height := 32;
  Btn100.OnClick := @EvPreset100;

  { ── Boolean group ── }
  GrpBool := TGroupBox.Create(Self);
  GrpBool.Parent := PnlRight;
  GrpBool.Left := 8;  GrpBool.Top := Y;
  GrpBool.Width := 440;  GrpBool.Height := 100;
  GrpBool.Anchors := [akTop, akLeft, akRight];
  GrpBool.Caption := ' Switch ';
  GrpBool.Font.Color := clWhite;
  GrpBool.Visible := False;

  LblBoolState := TLabel.Create(Self);
  LblBoolState.Parent := GrpBool;
  LblBoolState.Left := 10;  LblBoolState.Top := 30;
  LblBoolState.Font.Size := 16;
  LblBoolState.Font.Style := [fsBold];
  LblBoolState.Font.Color := RGBToColor(150, 150, 150);
  LblBoolState.Caption := 'OFF';

  BtnOn := TButton.Create(Self);
  BtnOn.Parent := GrpBool;
  BtnOn.Caption := 'ON';
  BtnOn.Left := 100;  BtnOn.Top := 26;
  BtnOn.Width := 120;  BtnOn.Height := 36;
  BtnOn.OnClick := @EvBoolOn;

  BtnOff := TButton.Create(Self);
  BtnOff.Parent := GrpBool;
  BtnOff.Caption := 'OFF';
  BtnOff.Left := 228;  BtnOff.Top := 26;
  BtnOff.Width := 120;  BtnOff.Height := 36;
  BtnOff.OnClick := @EvBoolOff;

  { ── Enum group ── }
  GrpEnum := TGroupBox.Create(Self);
  GrpEnum.Parent := PnlRight;
  GrpEnum.Left := 8;  GrpEnum.Top := Y;
  GrpEnum.Width := 440;  GrpEnum.Height := 80;
  GrpEnum.Anchors := [akTop, akLeft, akRight];
  GrpEnum.Caption := ' Selection ';
  GrpEnum.Font.Color := clWhite;
  GrpEnum.Visible := False;

  CmbEnum := TComboBox.Create(Self);
  CmbEnum.Parent := GrpEnum;
  CmbEnum.Left := 10;  CmbEnum.Top := 30;
  CmbEnum.Width := 300;
  CmbEnum.Anchors := [akTop, akLeft, akRight];
  CmbEnum.Style := csDropDownList;
  CmbEnum.OnChange := @EvEnumChange;

  { ── Read-only value group ── }
  GrpReadOnly := TGroupBox.Create(Self);
  GrpReadOnly.Parent := PnlRight;
  GrpReadOnly.Left := 8;  GrpReadOnly.Top := Y;
  GrpReadOnly.Width := 440;  GrpReadOnly.Height := 100;
  GrpReadOnly.Anchors := [akTop, akLeft, akRight];
  GrpReadOnly.Caption := ' Value (read-only) ';
  GrpReadOnly.Font.Color := clWhite;
  GrpReadOnly.Visible := False;

  LblROValue := TLabel.Create(Self);
  LblROValue.Parent := GrpReadOnly;
  LblROValue.Left := 10;  LblROValue.Top := 30;
  LblROValue.Font.Size := 18;
  LblROValue.Font.Style := [fsBold];
  LblROValue.Font.Color := RGBToColor(140, 180, 220);
  LblROValue.Caption := '';
  LblROValue.AutoSize := True;

  LblRONote := TLabel.Create(Self);
  LblRONote.Parent := GrpReadOnly;
  LblRONote.Left := 10;  LblRONote.Top := 70;
  LblRONote.Font.Size := 8;
  LblRONote.Font.Color := RGBToColor(120, 120, 120);
  LblRONote.Caption := 'This value is reported by the hardware and cannot be changed.';

  { ── Info group ── }
  GrpInfo := TGroupBox.Create(Self);
  GrpInfo.Parent := PnlRight;
  GrpInfo.Left := 8;  GrpInfo.Top := 220;
  GrpInfo.Width := 440;  GrpInfo.Height := 70;
  GrpInfo.Anchors := [akTop, akLeft, akRight];
  GrpInfo.Caption := ' Details ';
  GrpInfo.Font.Color := clWhite;
  GrpInfo.Visible := False;

  LblRange := TLabel.Create(Self);
  LblRange.Parent := GrpInfo;
  LblRange.Left := 10;  LblRange.Top := 22;
  LblRange.Font.Size := 9;
  LblRange.Font.Color := RGBToColor(170, 170, 170);

  LblRawVal := TLabel.Create(Self);
  LblRawVal.Parent := GrpInfo;
  LblRawVal.Left := 10;  LblRawVal.Top := 42;
  LblRawVal.Font.Size := 9;
  LblRawVal.Font.Color := RGBToColor(170, 170, 170);

  { ── Level Meters ── }
  GrpMeters := TGroupBox.Create(Self);
  GrpMeters.Parent := PnlRight;
  GrpMeters.Left := 8;  GrpMeters.Top := 310;
  GrpMeters.Width := 440;  GrpMeters.Height := 160;
  GrpMeters.Anchors := [akTop, akLeft, akRight];
  GrpMeters.Caption := ' Input Levels ';
  GrpMeters.Font.Color := clWhite;
  GrpMeters.Visible := False;

  for I := 0 to METER_MAX_CHANNELS - 1 do
  begin
    Y := 22 + I * 28;

    LblMeterCh[I] := TLabel.Create(Self);
    LblMeterCh[I].Parent := GrpMeters;
    LblMeterCh[I].Left := 10;  LblMeterCh[I].Top := Y + 1;
    LblMeterCh[I].Font.Size := 8;
    LblMeterCh[I].Font.Color := RGBToColor(180, 180, 180);
    LblMeterCh[I].Caption := Format('Ch%d', [I + 1]);
    LblMeterCh[I].Visible := False;

    PbxMeter[I] := TPaintBox.Create(Self);
    PbxMeter[I].Parent := GrpMeters;
    PbxMeter[I].Left := 50;  PbxMeter[I].Top := Y;
    PbxMeter[I].Width := 300;  PbxMeter[I].Height := 18;
    PbxMeter[I].Anchors := [akTop, akLeft, akRight];
    PbxMeter[I].Tag := I;
    PbxMeter[I].OnPaint := @EvMeterPaint;
    PbxMeter[I].Visible := False;

    LblDb[I] := TLabel.Create(Self);
    LblDb[I].Parent := GrpMeters;
    LblDb[I].Left := 360;  LblDb[I].Top := Y + 1;
    LblDb[I].Anchors := [akTop, akRight];
    LblDb[I].Width := 56;
    LblDb[I].Font.Size := 8;
    LblDb[I].Font.Color := RGBToColor(140, 140, 140);
    LblDb[I].Caption := '-inf dB';
    LblDb[I].Visible := False;

    LblClip[I] := TLabel.Create(Self);
    LblClip[I].Parent := GrpMeters;
    LblClip[I].Left := 420;  LblClip[I].Top := Y + 1;
    LblClip[I].Anchors := [akTop, akRight];
    LblClip[I].Font.Size := 7;
    LblClip[I].Font.Style := [fsBold];
    LblClip[I].Font.Color := RGBToColor(80, 80, 80);
    LblClip[I].Caption := 'CLIP';
    LblClip[I].Visible := False;
  end;

  BtnResetClip := TButton.Create(Self);
  BtnResetClip.Parent := GrpMeters;
  BtnResetClip.Caption := 'Reset Clip';
  BtnResetClip.Left := 10;  BtnResetClip.Top := 170;
  BtnResetClip.Width := 80;  BtnResetClip.Height := 24;
  BtnResetClip.OnClick := @EvResetClip;

  LblMeterNote := TLabel.Create(Self);
  LblMeterNote.Parent := GrpMeters;
  LblMeterNote.Left := 100;  LblMeterNote.Top := 174;
  LblMeterNote.Font.Size := 7;
  LblMeterNote.Font.Color := RGBToColor(100, 100, 100);
  LblMeterNote.Caption := '';
end;

{ ===== Helpers ===== }

function TMainForm.Sel: Integer;
var
  N: TTreeNode;
begin
  Result := -1;
  N := TvControls.Selected;
  if (N <> nil) and (N.Data <> nil) then
    Result := {%H-}PtrInt(N.Data) - 1;  { stored as index+1 so 0 means category }
end;

procedure TMainForm.SetStatus(const Msg: string; Err: Boolean);
begin
  LblStatus.Caption := Msg;
  if Err then
    LblStatus.Font.Color := RGBToColor(255, 90, 90)
  else
    LblStatus.Font.Color := RGBToColor(90, 220, 90);
end;

procedure TMainForm.HideAllGroups;
begin
  GrpVolume.Visible := False;
  GrpBool.Visible := False;
  GrpEnum.Visible := False;
  GrpReadOnly.Visible := False;
  GrpInfo.Visible := False;
end;

{ ===== Custom listbox drawing ===== }

procedure TMainForm.EvTreeSelect(Sender: TObject);
begin
  SyncToSelected;
end;

{ ===== Level meters ===== }

procedure TMainForm.StartMeter;
var
  I: Integer;
begin
  if FMeterThread <> nil then Exit;
  if not FBackend.Card.Found then Exit;

  { Hide all channel meters initially }
  for I := 0 to METER_MAX_CHANNELS - 1 do
  begin
    LblMeterCh[I].Visible := False;
    PbxMeter[I].Visible := False;
    LblDb[I].Visible := False;
    LblClip[I].Visible := False;
  end;

  FMeterChCount := 0;

  { Thread auto-detects HW Level Meter (Gen 4) or falls back to parecord (Gen 3) }
  FMeterThread := TMeterThread.Create(FBackend.Card.Index);
  FMeterThread.Start;
  FMeterTimer.Enabled := True;
  GrpMeters.Visible := True;
  LblMeterNote.Caption := 'Detecting meter source...';
end;

procedure TMainForm.StopMeter;
begin
  FMeterTimer.Enabled := False;
  if FMeterThread <> nil then
  begin
    FMeterThread.Stop;
    try FMeterThread.WaitFor; except end;
    FMeterThread.Free;
    FMeterThread := nil;
  end;
end;

procedure TMainForm.DrawMeter(APaintBox: TPaintBox; ALevel, APeakHold: Double;
  AClip: Boolean);
var
  W, H, FillW, GreenW, YellowW, RedW: Integer;
  GreenEnd, YellowEnd, PeakX: Integer;
begin
  W := APaintBox.Width;
  H := APaintBox.Height;

  FillW := Round(ALevel * W);
  if FillW > W then FillW := W;
  if FillW < 0 then FillW := 0;

  GreenEnd := Round(DbToMeterPos(DB_GREEN_MAX) * W);
  YellowEnd := Round(DbToMeterPos(DB_YELLOW_MAX) * W);

  { Background }
  APaintBox.Canvas.Brush.Color := RGBToColor(20, 20, 20);
  APaintBox.Canvas.FillRect(0, 0, W, H);

  if FillW > 0 then
  begin
    { Green }
    GreenW := FillW;
    if GreenW > GreenEnd then GreenW := GreenEnd;
    if GreenW > 0 then
    begin
      APaintBox.Canvas.Brush.Color := RGBToColor(30, 180, 60);
      APaintBox.Canvas.FillRect(0, 1, GreenW, H - 1);
    end;

    { Yellow }
    if FillW > GreenEnd then
    begin
      YellowW := FillW;
      if YellowW > YellowEnd then YellowW := YellowEnd;
      if YellowW > GreenEnd then
      begin
        APaintBox.Canvas.Brush.Color := RGBToColor(220, 200, 30);
        APaintBox.Canvas.FillRect(GreenEnd, 1, YellowW, H - 1);
      end;
    end;

    { Red }
    if FillW > YellowEnd then
    begin
      RedW := FillW;
      if RedW > W then RedW := W;
      APaintBox.Canvas.Brush.Color := RGBToColor(220, 40, 30);
      APaintBox.Canvas.FillRect(YellowEnd, 1, RedW, H - 1);
    end;
  end;

  { Zone tick marks }
  APaintBox.Canvas.Pen.Color := RGBToColor(60, 60, 60);
  APaintBox.Canvas.Pen.Style := psSolid;
  APaintBox.Canvas.Pen.Width := 1;
  APaintBox.Canvas.Line(GreenEnd, 0, GreenEnd, H);
  APaintBox.Canvas.Line(YellowEnd, 0, YellowEnd, H);

  { Peak hold marker }
  PeakX := Round(APeakHold * W);
  if PeakX > 1 then
  begin
    if PeakX >= YellowEnd then
      APaintBox.Canvas.Pen.Color := RGBToColor(255, 60, 40)
    else if PeakX >= GreenEnd then
      APaintBox.Canvas.Pen.Color := RGBToColor(255, 230, 40)
    else
      APaintBox.Canvas.Pen.Color := RGBToColor(100, 255, 120);
    APaintBox.Canvas.Pen.Width := 2;
    APaintBox.Canvas.Line(PeakX, 0, PeakX, H);
    APaintBox.Canvas.Pen.Width := 1;
  end;

  { Border — red when clipping }
  APaintBox.Canvas.Brush.Style := bsClear;
  if AClip then
    APaintBox.Canvas.Pen.Color := RGBToColor(255, 40, 30)
  else
    APaintBox.Canvas.Pen.Color := RGBToColor(60, 60, 60);
  APaintBox.Canvas.Rectangle(0, 0, W, H);
  APaintBox.Canvas.Brush.Style := bsSolid;
end;

procedure TMainForm.EvMeterPaint(Sender: TObject);
var
  Ch: Integer;
begin
  Ch := (Sender as TPaintBox).Tag;
  if (Ch < 0) or (Ch >= METER_MAX_CHANNELS) then Exit;
  DrawMeter(PbxMeter[Ch], DbToMeterPos(FLastLevels.PeakdB[Ch]),
    FPeakHold[Ch], FClipHold[Ch]);
end;

procedure TMainForm.EvMeterTimer(Sender: TObject);
var
  Ch, BtnY, I: Integer;
  Pos: Double;
begin
  if FMeterThread = nil then Exit;

  if not FMeterThread.Running then
  begin
    if FMeterThread.ErrorMsg <> '' then
      LblMeterNote.Caption := FMeterThread.ErrorMsg
    else
      LblMeterNote.Caption := 'Meter stopped';
    Exit;
  end;

  FLastLevels := FMeterThread.GetLevels;

  if not FLastLevels.Active then Exit;

  { First time we get data — configure the visible channels }
  if (FLastLevels.NumChannels > 0) and (FMeterChCount <> FLastLevels.NumChannels) then
  begin
    FMeterChCount := FLastLevels.NumChannels;
    if FMeterChCount > METER_MAX_CHANNELS then
      FMeterChCount := METER_MAX_CHANNELS;

    { Label channels based on Gen 4 Solo mapping }
    for I := 0 to METER_MAX_CHANNELS - 1 do
    begin
      LblMeterCh[I].Visible := (I < FMeterChCount);
      PbxMeter[I].Visible := (I < FMeterChCount);
      LblDb[I].Visible := (I < FMeterChCount);
      LblClip[I].Visible := (I < FMeterChCount);

      { Reposition for compact rows (20px each) }
      if I < FMeterChCount then
      begin
        LblMeterCh[I].Top := 20 + I * 20 + 2;
        PbxMeter[I].Top := 20 + I * 20;
        PbxMeter[I].Height := 16;
        LblDb[I].Top := 20 + I * 20 + 2;
        LblClip[I].Top := 20 + I * 20 + 2;
      end;
    end;

    BtnY := 20 + FMeterChCount * 20 + 6;
    GrpMeters.Height := BtnY + 30;
    BtnResetClip.Top := BtnY;
    LblMeterNote.Top := BtnY + 4;

    if FMeterThread.HasHWMeter then
      LblMeterNote.Caption := Format('HW Level Meter (%d ch)', [FMeterChCount])
    else
      LblMeterNote.Caption := Format('PulseAudio capture (%d ch)', [FMeterChCount]);
  end;

  for Ch := 0 to FMeterChCount - 1 do
  begin
    Pos := DbToMeterPos(FLastLevels.PeakdB[Ch]);

    if Pos > FPeakHold[Ch] then
    begin
      FPeakHold[Ch] := Pos;
      FPeakHoldTick[Ch] := 30;
    end
    else
    begin
      if FPeakHoldTick[Ch] > 0 then
        Dec(FPeakHoldTick[Ch])
      else
        FPeakHold[Ch] := FPeakHold[Ch] * 0.95;
    end;

    if FLastLevels.Clipping[Ch] then
      FClipHold[Ch] := True;

    if FLastLevels.PeakdB[Ch] > -60 then
      LblDb[Ch].Caption := Format('%.0f dB', [FLastLevels.PeakdB[Ch]])
    else
      LblDb[Ch].Caption := '-inf dB';

    if FClipHold[Ch] then
    begin
      LblClip[Ch].Font.Color := RGBToColor(255, 40, 30);
      LblClip[Ch].Caption := 'CLIP!';
    end
    else
    begin
      LblClip[Ch].Font.Color := RGBToColor(80, 80, 80);
      LblClip[Ch].Caption := 'CLIP';
    end;

    PbxMeter[Ch].Invalidate;
  end;
end;

procedure TMainForm.EvResetClip(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to METER_MAX_CHANNELS - 1 do
  begin
    FClipHold[I] := False;
    FPeakHold[I] := 0;
  end;
end;

{ ===== Rescan / Refresh ===== }

procedure TMainForm.DoRescan;
begin
  FRefreshTimer.Enabled := False;
  StopMeter;

  if FBackend.DetectCard then
  begin
    LblTitle.Caption := UpperCase(FBackend.Card.Name);
    if FBackend.Card.Generation > 0 then
    begin
      LblTitle.Caption := UpperCase(FBackend.Card.Name);
      SetStatus(Format('Gen %d  |  Card %d  |  %s',
        [FBackend.Card.Generation, FBackend.Card.Index, FBackend.Card.LongName]));
    end
    else
    begin
      LblTitle.Caption := UpperCase(FBackend.Card.Name);
      SetStatus(Format('Card %d  |  %s',
        [FBackend.Card.Index, FBackend.Card.LongName]));
    end;

    FBackend.ScanControls;
    RefreshList;
    if TvControls.Items.Count > 0 then
    begin
      { Select first leaf node }
      if (TvControls.Items.GetFirstNode <> nil) and
         (TvControls.Items.GetFirstNode.GetFirstChild <> nil) then
        TvControls.Selected := TvControls.Items.GetFirstNode.GetFirstChild;
    end;
    SyncToSelected;
    FRefreshTimer.Enabled := True;
    StartMeter;
  end
  else
  begin
    LblTitle.Caption := 'SCARLETT';
    SetStatus('No device found — connect and click Rescan', True);
    TvControls.Items.Clear;
    HideAllGroups;
    GrpMeters.Visible := False;
    LblCtrlName.Caption := 'No device';
    LblCtrlType.Caption := '';
  end;
end;

procedure TMainForm.AutoFitLeftPanel;
begin
  { No-op: panel is manually resizable via splitter }
end;

function ControlCategory(const AName: string): string;
var
  N: string;
begin
  N := LowerCase(AName);

  { System / read-only info }
  if (Pos('firmware', N) > 0) or (Pos('usb internal', N) > 0) or
     (Pos('sync status', N) > 0) or (Pos('channel map', N) > 0) or
     (Pos('level meter', N) > 0) then
    Result := 'System Info'

  { Autogain (2i2+) }
  else if Pos('autogain', N) > 0 then
    Result := 'Autogain'

  { Safe mode (2i2+) }
  else if Pos('safe', N) > 0 then
    Result := 'Input Safety'

  { Input gain volumes (2i2+) }
  else if (Pos('line in', N) > 0) and (Pos('gain', N) > 0) then
    Result := 'Input Gain'

  { Link (2i2+) }
  else if Pos('link', N) > 0 then
    Result := 'Input Settings'

  { Line In settings: Level, Air, Phantom, Input Select }
  else if (Pos('line in', N) > 0) or (Pos('phantom', N) > 0) or
          (Pos('input select', N) > 0) then
    Result := 'Input Settings'

  { PCM routing }
  else if (Pos('pcm', N) > 0) and (Pos('input capture', N) > 0) then
    Result := 'PCM Routing'
  else if Pos('pcm', N) > 0 then
    Result := 'PCM Routing'

  { DSP }
  else if Pos('dsp', N) > 0 then
    Result := 'DSP'

  { Outputs }
  else if (Pos('analogue output', N) > 0) or (Pos('direct monitor', N) > 0) then
    Result := 'Outputs'

  { Mixer input routing }
  else if Pos('mixer input', N) > 0 then
    Result := 'Mixer Routing'

  { Monitor mixes — 2i2 style: "Monitor 1 Mix A", "Monitor 2 Mix B" etc }
  else if Pos('monitor', N) > 0 then
  begin
    if Pos('monitor 1 mix a', N) > 0 then Result := 'Monitor 1 Mix A'
    else if Pos('monitor 1 mix b', N) > 0 then Result := 'Monitor 1 Mix B'
    else if Pos('monitor 2 mix a', N) > 0 then Result := 'Monitor 2 Mix A'
    else if Pos('monitor 2 mix b', N) > 0 then Result := 'Monitor 2 Mix B'
    { Solo style: "Monitor Mix A" }
    else if Pos('monitor mix a', N) > 0 then Result := 'Monitor Mix A'
    else if Pos('monitor mix b', N) > 0 then Result := 'Monitor Mix B'
    else Result := 'Monitor Mix';
  end

  { Mix buses }
  else if Pos('mix a', N) > 0 then Result := 'Mix A'
  else if Pos('mix b', N) > 0 then Result := 'Mix B'
  else if Pos('mix c', N) > 0 then Result := 'Mix C'
  else if Pos('mix d', N) > 0 then Result := 'Mix D'
  else if Pos('mix e', N) > 0 then Result := 'Mix E'
  else if Pos('mix f', N) > 0 then Result := 'Mix F'

  else
    Result := 'Other';
end;

function BuildNodeText(const Ctrl: TAlsaMixerControl; RO: Boolean): string;
var
  ValStr: string;
begin
  if RO then
  begin
    case Ctrl.Kind of
      ckVolume:  ValStr := IntToStr(Ctrl.CurVal);
      ckBoolean: begin if Ctrl.BoolVal then ValStr := 'ON' else ValStr := 'OFF'; end;
      ckEnum:    ValStr := Ctrl.EnumVal;
    else
      ValStr := IntToStr(Ctrl.CurVal);
    end;
    Result := Format('%s = %s', [Ctrl.CtrlName, ValStr]);
  end
  else
  begin
    case Ctrl.Kind of
      ckVolume:  ValStr := Format('[%d%%]', [Ctrl.Percent]);
      ckBoolean: begin if Ctrl.BoolVal then ValStr := '[ON]' else ValStr := '[OFF]'; end;
      ckEnum:    ValStr := '[' + Ctrl.EnumVal + ']';
    else
      ValStr := '';
    end;
    Result := Format('%s  %s', [Ctrl.CtrlName, ValStr]);
  end;
end;

procedure TMainForm.RefreshList;
var
  I, Idx: Integer;
  Ctrl: TAlsaMixerControl;
  S, Cat: string;
  CatNode, ItemNode, N: TTreeNode;
  FoundIdx: Integer;
  CatNodes: TStringList;
begin
  { If tree is empty, do a full build }
  if TvControls.Items.Count = 0 then
  begin
    TvControls.Items.BeginUpdate;
    try
      CatNodes := TStringList.Create;
      try
        CatNodes.Sorted := False;
        for I := 0 to FBackend.ControlCount - 1 do
        begin
          Ctrl := FBackend.Controls[I];
          Cat := ControlCategory(Ctrl.CtrlName);

          FoundIdx := CatNodes.IndexOf(Cat);
          if FoundIdx >= 0 then
            CatNode := TTreeNode(CatNodes.Objects[FoundIdx])
          else
          begin
            CatNode := TvControls.Items.Add(nil, Cat);
            CatNode.Data := nil;
            CatNodes.AddObject(Cat, CatNode);
          end;

          S := BuildNodeText(Ctrl, IsReadOnly(Ctrl));
          ItemNode := TvControls.Items.AddChild(CatNode, S);
          ItemNode.Data := {%H-}Pointer(PtrInt(I + 1));
        end;
      finally
        CatNodes.Free;
      end;

      { Expand important categories, collapse mix buses }
      CatNode := TvControls.Items.GetFirstNode;
      while CatNode <> nil do
      begin
        Cat := CatNode.Text;
        if (Cat = 'System Info') or (Cat = 'Input Settings') or
           (Cat = 'Input Gain') or (Cat = 'Input Safety') or
           (Cat = 'Autogain') or
           (Cat = 'Outputs') or (Cat = 'PCM Routing') or
           (Cat = 'DSP') or (Cat = 'Mixer Routing') then
          CatNode.Expanded := True
        else
          CatNode.Expanded := False;
        CatNode := CatNode.GetNextSibling;
      end;
    finally
      TvControls.Items.EndUpdate;
    end;
  end
  else
  begin
    { Update text only — preserve expand/collapse and selection }
    N := TvControls.Items.GetFirstNode;
    while N <> nil do
    begin
      if N.Data <> nil then
      begin
        Idx := {%H-}PtrInt(N.Data) - 1;
        if (Idx >= 0) and (Idx < FBackend.ControlCount) then
        begin
          Ctrl := FBackend.Controls[Idx];
          S := BuildNodeText(Ctrl, IsReadOnly(Ctrl));
          if N.Text <> S then
            N.Text := S;
        end;
      end;
      N := N.GetNext;
    end;
  end;

  AutoFitLeftPanel;
end;

procedure TMainForm.SyncToSelected;
var
  Idx, I, InfoTop: Integer;
  Ctrl: TAlsaMixerControl;
  RO: Boolean;
begin
  Idx := Sel;
  if (Idx < 0) or (Idx >= FBackend.ControlCount) then
  begin
    LblCtrlName.Caption := 'Select a control';
    LblCtrlType.Caption := '';
    HideAllGroups;
    Exit;
  end;

  Ctrl := FBackend.Controls[Idx];
  LblCtrlName.Caption := Ctrl.CtrlName;
  RO := IsReadOnly(Ctrl);

  HideAllGroups;

  FUpdating := True;
  try
    if RO then
    begin
      { Show read-only display }
      case Ctrl.Kind of
        ckVolume:
          begin
            LblCtrlType.Caption := 'Integer value (read-only)';
            LblROValue.Caption := IntToStr(Ctrl.CurVal);
          end;
        ckBoolean:
          begin
            LblCtrlType.Caption := 'Switch (read-only)';
            if Ctrl.BoolVal then LblROValue.Caption := 'ON'
            else LblROValue.Caption := 'OFF';
          end;
        ckEnum:
          begin
            LblCtrlType.Caption := 'Selector (read-only)';
            LblROValue.Caption := Ctrl.EnumVal;
          end;
      else
        LblCtrlType.Caption := 'Value (read-only)';
        LblROValue.Caption := IntToStr(Ctrl.CurVal);
      end;
      GrpReadOnly.Visible := True;
      InfoTop := GrpReadOnly.Top + GrpReadOnly.Height + 8;
    end
    else
    begin
      { Show editable controls }
      case Ctrl.Kind of
        ckVolume:
          begin
            LblCtrlType.Caption := 'Volume / Integer control';
            TrkVolume.Position := Ctrl.Percent;
            LblVolVal.Caption := Format('%d%%', [Ctrl.Percent]);
            GrpVolume.Visible := True;
            InfoTop := GrpVolume.Top + GrpVolume.Height + 8;
          end;
        ckBoolean:
          begin
            LblCtrlType.Caption := 'Switch / Boolean control';
            if Ctrl.BoolVal then
            begin
              LblBoolState.Caption := 'ON';
              LblBoolState.Font.Color := RGBToColor(80, 220, 100);
            end
            else
            begin
              LblBoolState.Caption := 'OFF';
              LblBoolState.Font.Color := RGBToColor(150, 150, 150);
            end;
            GrpBool.Visible := True;
            InfoTop := GrpBool.Top + GrpBool.Height + 8;
          end;
        ckEnum:
          begin
            LblCtrlType.Caption := 'Selector / Enumerated control';
            CmbEnum.Items.Clear;
            if Assigned(Ctrl.EnumItems) then
            begin
              for I := 0 to Ctrl.EnumItems.Count - 1 do
                CmbEnum.Items.Add(Ctrl.EnumItems[I]);
              CmbEnum.ItemIndex := Ctrl.CurVal;
            end;
            GrpEnum.Visible := True;
            InfoTop := GrpEnum.Top + GrpEnum.Height + 8;
          end;
      else
        InfoTop := 220;
      end;
    end;

    { Info group }
    GrpInfo.Top := InfoTop;
    GrpInfo.Visible := True;
    case Ctrl.Kind of
      ckVolume:
        begin
          LblRange.Caption := Format('Range: %d .. %d', [Ctrl.MinVal, Ctrl.MaxVal]);
          LblRawVal.Caption := Format('Raw value: %d  (%d%%)', [Ctrl.CurVal, Ctrl.Percent]);
        end;
      ckBoolean:
        begin
          LblRange.Caption := 'Type: Boolean (on/off)';
          if Ctrl.BoolVal then LblRawVal.Caption := 'Value: ON (1)'
          else LblRawVal.Caption := 'Value: OFF (0)';
        end;
      ckEnum:
        begin
          if Assigned(Ctrl.EnumItems) then
            LblRange.Caption := Format('Options: %d items', [Ctrl.EnumItems.Count])
          else
            LblRange.Caption := '';
          LblRawVal.Caption := Format('Current: %s (index %d)', [Ctrl.EnumVal, Ctrl.CurVal]);
        end;
    end;

    { Position meters below info }
    GrpMeters.Top := GrpInfo.Top + GrpInfo.Height + 8;
  finally
    FUpdating := False;
  end;
end;

{ ===== Control events ===== }

procedure TMainForm.EvRescan(Sender: TObject);
begin
  DoRescan;
end;

procedure TMainForm.EvVolumeChange(Sender: TObject);
begin
  if FUpdating then Exit;
  if (Sel < 0) or (Sel >= FBackend.ControlCount) then Exit;
  LblVolVal.Caption := Format('%d%%', [TrkVolume.Position]);
  FBackend.SetVolume(Sel, TrkVolume.Position);
  FBackend.RefreshControl(Sel);
  LblRawVal.Caption := Format('Raw value: %d  (%d%%)',
    [FBackend.Controls[Sel].CurVal, FBackend.Controls[Sel].Percent]);
  RefreshList;
end;

procedure TMainForm.EvMute(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try TrkVolume.Position := 0; LblVolVal.Caption := '0%';
  finally FUpdating := False; end;
  if Sel >= 0 then begin FBackend.SetVolume(Sel, 0); FBackend.RefreshControl(Sel); RefreshList; end;
end;

procedure TMainForm.EvPreset25(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try TrkVolume.Position := 25; LblVolVal.Caption := '25%';
  finally FUpdating := False; end;
  if Sel >= 0 then begin FBackend.SetVolume(Sel, 25); FBackend.RefreshControl(Sel); RefreshList; end;
end;

procedure TMainForm.EvPreset50(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try TrkVolume.Position := 50; LblVolVal.Caption := '50%';
  finally FUpdating := False; end;
  if Sel >= 0 then begin FBackend.SetVolume(Sel, 50); FBackend.RefreshControl(Sel); RefreshList; end;
end;

procedure TMainForm.EvPreset75(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try TrkVolume.Position := 75; LblVolVal.Caption := '75%';
  finally FUpdating := False; end;
  if Sel >= 0 then begin FBackend.SetVolume(Sel, 75); FBackend.RefreshControl(Sel); RefreshList; end;
end;

procedure TMainForm.EvPreset100(Sender: TObject);
begin
  if FUpdating then Exit;
  FUpdating := True;
  try TrkVolume.Position := 100; LblVolVal.Caption := '100%';
  finally FUpdating := False; end;
  if Sel >= 0 then begin FBackend.SetVolume(Sel, 100); FBackend.RefreshControl(Sel); RefreshList; end;
end;

procedure TMainForm.EvBoolOn(Sender: TObject);
begin
  if (Sel < 0) or (Sel >= FBackend.ControlCount) then Exit;
  FBackend.SetBoolean(Sel, True);
  FBackend.RefreshControl(Sel);
  RefreshList;
  SyncToSelected;
end;

procedure TMainForm.EvBoolOff(Sender: TObject);
begin
  if (Sel < 0) or (Sel >= FBackend.ControlCount) then Exit;
  FBackend.SetBoolean(Sel, False);
  FBackend.RefreshControl(Sel);
  RefreshList;
  SyncToSelected;
end;

procedure TMainForm.EvEnumChange(Sender: TObject);
begin
  if FUpdating then Exit;
  if (Sel < 0) or (Sel >= FBackend.ControlCount) then Exit;
  if CmbEnum.ItemIndex < 0 then Exit;
  FBackend.SetEnum(Sel, CmbEnum.Items[CmbEnum.ItemIndex]);
  FBackend.RefreshControl(Sel);
  RefreshList;
  SyncToSelected;
end;

procedure TMainForm.EvPollTimer(Sender: TObject);
var
  I: Integer;
  P: TAlsaMixerControl;
  Dirty: Boolean;
begin
  if FBackend = nil then Exit;
  if not FBackend.Card.Found then Exit;

  { Only refresh controls tied to physical buttons:
    - Boolean switches (48V, Direct Monitor, Autogain, Safe, Link)
    - Line In enums (Inst/Line, Air, Input Select)
    - Autogain status (changes during autogain process) }
  Dirty := False;
  for I := 0 to FBackend.ControlCount - 1 do
  begin
    P := FBackend.Controls[I];
    if (P.Kind = ckBoolean) or
       ((P.Kind = ckEnum) and (
         (Pos('Line In', P.CtrlName) > 0) or
         (Pos('Input Select', P.CtrlName) > 0) or
         (Pos('Autogain Status', P.CtrlName) > 0) or
         (Pos('Direct Monitor', P.CtrlName) > 0)
       )) then
    begin
      FBackend.RefreshControl(I);
      Dirty := True;
    end;
  end;

  if Dirty then
  begin
    RefreshList;
    SyncToSelected;
  end;
end;

procedure TMainForm.EvSavePreset(Sender: TObject);
var
  Dlg: TSaveDialog;
  SL: TStringList;
  I: Integer;
  Ctrl: TAlsaMixerControl;
  ValStr: string;
begin
  if FBackend = nil then Exit;
  if not FBackend.Card.Found then Exit;

  Dlg := TSaveDialog.Create(Self);
  try
    Dlg.Title := 'Save Preset';
    Dlg.Filter := 'Scarlett Preset (*.scp)|*.scp|All files (*.*)|*.*';
    Dlg.DefaultExt := '.scp';
    Dlg.InitialDir := GetUserDir;
    if not Dlg.Execute then Exit;

    SL := TStringList.Create;
    try
      SL.Add('# Scarlett Preset');
      SL.Add('# Card: ' + FBackend.Card.LongName);
      SL.Add('# Date: ' + DateTimeToStr(Now));
      SL.Add('');

      for I := 0 to FBackend.ControlCount - 1 do
      begin
        Ctrl := FBackend.Controls[I];
        if not Ctrl.Writable then Continue;
        if IsReadOnly(Ctrl) then Continue;

        case Ctrl.Kind of
          ckVolume:  ValStr := IntToStr(Ctrl.CurVal);
          ckBoolean: begin if Ctrl.BoolVal then ValStr := 'on' else ValStr := 'off'; end;
          ckEnum:    ValStr := Ctrl.EnumVal;  { save by name }
        else
          Continue;
        end;

        SL.Add(Format('%d=%s', [Ctrl.NumID, ValStr]));
      end;

      SL.SaveToFile(Dlg.FileName);
      SetStatus(Format('Preset saved: %s', [ExtractFileName(Dlg.FileName)]));
    finally
      SL.Free;
    end;
  finally
    Dlg.Free;
  end;
end;

procedure TMainForm.EvLoadPreset(Sender: TObject);
var
  Dlg: TOpenDialog;
  SL: TStringList;
  I, NumID: Integer;
  Line, ValStr: string;
  EqPos: Integer;
  Ctrl: TAlsaMixerControl;
  J, Applied: Integer;
begin
  if FBackend = nil then Exit;
  if not FBackend.Card.Found then Exit;

  Dlg := TOpenDialog.Create(Self);
  try
    Dlg.Title := 'Load Preset';
    Dlg.Filter := 'Scarlett Preset (*.scp)|*.scp|All files (*.*)|*.*';
    Dlg.InitialDir := GetUserDir;
    if not Dlg.Execute then Exit;
    if not FileExists(Dlg.FileName) then Exit;

    if MessageDlg('Load Preset',
      'This will overwrite all current mixer settings.' + LineEnding +
      'Continue?', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;

    SL := TStringList.Create;
    try
      SL.LoadFromFile(Dlg.FileName);
      Applied := 0;

      for I := 0 to SL.Count - 1 do
      begin
        Line := Trim(SL[I]);
        if (Line = '') or (Line[1] = '#') then Continue;

        EqPos := Pos('=', Line);
        if EqPos < 2 then Continue;

        NumID := StrToIntDef(Copy(Line, 1, EqPos - 1), -1);
        if NumID < 0 then Continue;
        ValStr := Copy(Line, EqPos + 1, Length(Line));

        { Find matching control and apply }
        for J := 0 to FBackend.ControlCount - 1 do
        begin
          Ctrl := FBackend.Controls[J];
          if Ctrl.NumID = NumID then
          begin
            if not Ctrl.Writable then Break;
            if IsReadOnly(Ctrl) then Break;

            case Ctrl.Kind of
              ckVolume:
                FBackend.SetVolumeRaw(J, StrToInt64Def(ValStr, 0));
              ckBoolean:
                FBackend.SetBoolean(J, (ValStr = 'on') or (ValStr = '1'));
              ckEnum:
                FBackend.SetEnum(J, ValStr);
            end;
            Inc(Applied);
            Break;
          end;
        end;
      end;

      { Refresh everything }
      FBackend.RefreshAll;
      TvControls.Items.Clear;  { force full rebuild }
      RefreshList;
      SyncToSelected;

      SetStatus(Format('Preset loaded: %d settings applied', [Applied]));
    finally
      SL.Free;
    end;
  finally
    Dlg.Free;
  end;
end;

procedure TMainForm.EvAboutClick(Sender: TObject);
begin
  MessageDlg('Scarlett Controller',
    'Scarlett Controller v1.1' + LineEnding + LineEnding +
    'ALSA mixer GUI for Focusrite Scarlett' + LineEnding +
    'USB audio interfaces on Linux.' + LineEnding + LineEnding +
    'Features:' + LineEnding +
    '  - Volume, switch, and selector controls' + LineEnding +
    '  - Real-time input level metering' + LineEnding +
    '  - Peak hold and clip detection' + LineEnding +
    '  - Save/Load presets' + LineEnding +
    '  - Read-only display for firmware/channel info' + LineEnding + LineEnding +
    'Supports Scarlett Solo / 2i2 / 4i4 / 8i6 / 18i8 / 18i20' + LineEnding +
    'Gen 1 / 2 / 3 / 4' + LineEnding +
    'Built with Free Pascal and Lazarus LCL.',
    mtInformation, [mbOK], 0);
end;

end.
