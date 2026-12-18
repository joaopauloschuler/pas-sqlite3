{
  SPDX-License-Identifier: blessing

  This work is dedicated to all human kind, and also to all non-human kinds.
}
{$I ../passqlite3.inc}
unit TestFts3Common;

interface

{ These probes need the sibling shell's FTS4 support. The timing script
  contains only inserts, while each differential query must return rows. }
function RunFtsOracle(const script, rowSeparator: AnsiString;
  requireRows: Boolean = True): AnsiString;

implementation

uses SysUtils, Process;

function RunFtsOracle(const script, rowSeparator: AnsiString;
  requireRows: Boolean): AnsiString;
var
  cli: TProcess;
  chunk: AnsiString;
  n: LongInt;
begin
  cli := TProcess.Create(nil);
  try
    { run_regression.sh changes cwd for each bin/Test* executable. }
    cli.Executable := ExpandFileName(ExtractFilePath(ParamStr(0)) + '../../sqlite3/sqlite3');
    if not FileExists(cli.Executable) then begin
      WriteLn(StdErr, 'FAIL: missing SQLite FTS oracle at ', cli.Executable);
      Halt(1);
    end;
    cli.Parameters.Add('-batch');
    cli.Parameters.Add('-noinit');
    cli.Parameters.Add('-bail');
    cli.Parameters.Add(':memory:');
    cli.Options := [poUsePipes, poStderrToOutput];
    cli.Execute;

    { The 1000-row script is too large for a single argv entry. These
      scripts emit only a small result set after the inserts finish. }
    cli.Input.WriteBuffer(script[1], Length(script));
    cli.CloseInput;
    Result := '';
    SetLength(chunk, 4096);
    repeat
      n := cli.Output.Read(chunk[1], Length(chunk));
      if n > 0 then Result := Result + Copy(chunk, 1, n);
    until n <= 0;
    cli.WaitOnExit;
    if cli.ExitStatus <> 0 then begin
      WriteLn(StdErr, 'FAIL: ', cli.Executable, ' exited with status ', cli.ExitStatus, ' ', Result);
      Halt(1);
    end;
    Result := StringReplace(Trim(Result), #13, '', [rfReplaceAll]);
    if requireRows and (Result = '') then begin
      WriteLn(StdErr, 'FAIL: no rows from ', cli.Executable);
      Halt(1);
    end;
    Result := StringReplace(Result, #10, rowSeparator, [rfReplaceAll]);
  finally
    cli.Free;
  end;
end;

end.
