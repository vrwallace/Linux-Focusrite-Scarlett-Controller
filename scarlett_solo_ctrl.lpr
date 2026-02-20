program scarlett_solo_ctrl;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, // this includes the LCL widgetset
  Forms,
  UMain,
  UAlsaBackend,
  UMeter;

{$R *.res}

begin
  RequireDerivedFormResource := True;
  Application.Title := 'Scarlett Solo Controller';
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
