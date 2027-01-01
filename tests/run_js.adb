--  run_js [-m] <file.js>: run a script (-m: a module, with the modules it
--  imports; node:x comes from lib/ beside bin/); console.log goes to standard output, an
--  uncaught error or an unsupported construct to standard error (exit 1).
--
--  run_js -t <prelude.js> script|strict|module <file.js>: for test262 (see
--  tests/test262.mjs). How it ended comes first on standard error.
with Ada.Command_Line;
with Ada.Text_IO;
with Ada.Streams.Stream_IO;
with Interpres.Lexer; use Interpres.Lexer;
with Interpres.VM;

procedure Run_JS is
   use Ada.Streams.Stream_IO;
   F : File_Type;

   type Text_Access is access Text;
   function Read_Text (Path : String) return Text_Access is
   begin
      Open (F, In_File, Path);
      declare
         N : constant Natural := Natural (Size (F));
         S : constant Text_Access := new Text (1 .. N);
         B : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (N));
         Got : Ada.Streams.Stream_Element_Offset;
      begin
         Read (F, B, Got);
         for K in 1 .. N loop
            S (K) := Interpres.Byte (B (Ada.Streams.Stream_Element_Offset (K)));
         end loop;
         Close (F);
         return S;
      end;
   end Read_Text;
begin
   if Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) = "-t" then
      declare
         Kind    : constant String := Ada.Command_Line.Argument (3);
         Message : String (1 .. 400);
         Last    : Natural;
         Status  : Interpres.VM.Run_Status;
         use type Interpres.VM.Run_Status;
      begin
         Interpres.VM.Run_Test (Read_Text (Ada.Command_Line.Argument (2)).all, Ada.Command_Line.Argument (4),
                                Kind = "module", Kind = "strict", Status, Message, Last);
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Interpres.VM.Run_Status'Image (Status) & " "
                               & Message (1 .. Last));
         if Status /= Interpres.VM.Completed then
            Ada.Command_Line.Set_Exit_Status (1);
         end if;
         return;
      end;
   end if;
   if Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "-m" then
      declare
         Cmd     : constant String := Ada.Command_Line.Command_Name;
         Cut     : Natural := 0;
         Message : String (1 .. 400);
         Last    : Natural;
         Status  : Interpres.VM.Run_Status;
         use type Interpres.VM.Run_Status;
      begin
         for K in reverse Cmd'Range loop
            if Cmd (K) = '/' then
               Cut := K;
               exit;
            end if;
         end loop;
         Interpres.VM.Run_Module (Ada.Command_Line.Argument (2),
                                  (if Cut = 0 then "." else Cmd (Cmd'First .. Cut - 1)) & "/../lib",
                                  Status, Message, Last);
         if Status /= Interpres.VM.Completed then
            Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Message (1 .. Last));
            Ada.Command_Line.Set_Exit_Status (1);
         end if;
         return;
      end;
   end if;
   if Ada.Command_Line.Argument_Count /= 1 then
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "usage: run_js [-m] file.js");
      Ada.Command_Line.Set_Exit_Status (2);
      return;
   end if;
   declare
      S       : constant Text_Access := Read_Text (Ada.Command_Line.Argument (1));
      Message : String (1 .. 400);
      Last    : Natural;
      Status  : Interpres.VM.Run_Status;
      use type Interpres.VM.Run_Status;
   begin
      Interpres.VM.Run (S.all, Status, Message, Last);
      if Status /= Interpres.VM.Completed then
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Message (1 .. Last));
         Ada.Command_Line.Set_Exit_Status (1);
      end if;
   end;
end Run_JS;
