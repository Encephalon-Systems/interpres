--  run_sandboxed [options] <file.js>: runs one script nobody trusts, apart
--  from everything (see Sandbox), and then shows what it printed.
--
--    --time MS        5000       --memory MB   256      --output KB   1024 (most: 65536)
--    --json           one line: verdict, reason, message, output ...
--    --without-landlock   run where the kernel has none
--
--  The output goes to standard output and the verdict to standard error.
--  Exit: 0 finished, 1 failed, 2 usage, 3 stopped, 4 not run.
with Ada.Command_Line; use Ada.Command_Line;
with Ada.Characters.Handling; use Ada.Characters.Handling;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Ada.Text_IO.Text_Streams;
with Interpres.Lexer; use Interpres.Lexer;
with Interpres.VM;
with Sandbox; use Sandbox;

procedure Run_Sandboxed is

   Within  : Limits;
   As_JSON : Boolean := False;
   File    : Natural := 0;
   K       : Positive := 1;
   Bad     : Boolean := False;
   Script  : Byte_Text := new String'("");
   R       : Result;

   procedure Read_Script (Path : String) is
      use Ada.Streams.Stream_IO;
      F : File_Type;
   begin
      Open (F, In_File, Path);
      if Size (F) > Max_Input then
         Script := new String (1 .. Max_Input + 1);      --  (Run says it is too large)
      else
         Script := new String (1 .. Natural (Size (F)));
         String'Read (Stream (F), Script.all);
      end if;
      Close (F);
   end Read_Script;

   procedure Say (T : String) is
   begin
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, T);
   end Say;

   procedure Print (T : String) is
   begin
      String'Write (Ada.Text_IO.Text_Streams.Stream (Ada.Text_IO.Standard_Output), T);
   end Print;

   function Number (N : Natural) return String is (N'Image (2 .. N'Image'Last));

   procedure Limit (To : out Positive) is
   begin
      K := K + 1;
      To := Positive'Value (Argument (K));
   end Limit;

   --  Interpres as the guest.
   procedure Run_Script (Input : String; Ended : out Guest_End; Message : out String; Last : out Natural) is
      type Text_Access is access Text;
      S      : constant Text_Access := new Text (1 .. Input'Length);
      Status : Interpres.VM.Run_Status;
   begin
      for K in S'Range loop
         S (K) := Character'Pos (Input (Input'First + K - 1));
      end loop;
      Interpres.VM.Run (S.all, Status, Message, Last);
      Ended := (case Status is
                   when Interpres.VM.Completed => Completed,
                   when Interpres.VM.Out_Of_Memory => Out_Of_Memory,
                   when Interpres.VM.Internal_Error => Broken,
                   when others => Own_Error);
   end Run_Script;

   procedure In_Sandbox is new Inside (Prepare => Interpres.VM.Isolate, Guest => Run_Script);

begin
   In_Sandbox;

   begin
      while K <= Argument_Count loop
         if Argument (K) = "--time" then
            Limit (Within.Time_Ms);
         elsif Argument (K) = "--memory" then
            Limit (Within.Memory_MB);
         elsif Argument (K) = "--output" then
            Limit (Within.Output_KB);
         elsif Argument (K) = "--json" then
            As_JSON := True;
         elsif Argument (K) = "--without-landlock" then
            Within.Without_Landlock := True;
         elsif File = 0 and then (Argument (K)'Length = 0 or else Argument (K) (1) /= '-') then
            File := K;
         else
            Bad := True;
         end if;
         K := K + 1;
      end loop;
   exception
      when Constraint_Error => Bad := True;
   end;
   if Bad or else File = 0 then
      Say ("usage: run_sandboxed [--time MS] [--memory MB] [--output KB] [--json] [--without-landlock] file.js");
      Set_Exit_Status (2);
      return;
   end if;

   begin
      Read_Script (Argument (File));
      Run (Script.all, Within, R);
   exception
      when Ada.Streams.Stream_IO.Name_Error | Ada.Streams.Stream_IO.Use_Error =>
         R.Message := new String'("cannot read the script");
         R.Output := new String'("");
   end;

   if As_JSON then
      Print ("{""verdict"":""" & To_Lower (R.Outcome'Image) & """,""reason"":"
             & (if R.Reason = None then "null" else """" & To_Lower (R.Reason'Image) & """")
             & ",""message"":" & JSON (R.Message.all) & ",""time_ms"":" & Number (R.Elapsed_Ms)
             & ",""peak_memory_kb"":" & Number (R.Peak_Kbytes) & ",""output"":" & JSON (R.Output.all) & "}" & ASCII.LF);
   else
      Print (Plain (R.Output.all));
      Say ("[sandbox] " & To_Lower (R.Outcome'Image)
           & (if R.Reason = None then "" else " (" & To_Lower (R.Reason'Image) & ")")
           & (if R.Message.all = "" then "" else ": " & Plain (R.Message.all, One_Line => True)));
   end if;
   Set_Exit_Status (case R.Outcome is when Finished => 0, when Failed => 1, when Stopped => 3, when Not_Run => 4);
end Run_Sandboxed;
