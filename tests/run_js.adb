--  run_js [-m] <file.js>: run a script (-m: a module, with the modules it
--  imports; node:x comes from lib/ beside bin/); console.log goes to standard output, an
--  uncaught error or an unsupported construct to standard error (exit 1).
with Ada.Command_Line;
with Ada.Text_IO;
with Ada.Streams.Stream_IO;
with Interpres.Lexer; use Interpres.Lexer;
with Interpres.VM;

procedure Run_JS is
   use Ada.Streams.Stream_IO;
   F : File_Type;
begin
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
   Open (F, In_File, Ada.Command_Line.Argument (1));
   declare
      N : constant Natural := Natural (Size (F));
      type Text_Access is access Text;
      S : constant Text_Access := new Text (1 .. N);
      Message : String (1 .. 400);
      Last    : Natural;
      Status  : Interpres.VM.Run_Status;
      use type Interpres.VM.Run_Status;
   begin
      if N > 0 then
         declare
            subtype Buf is Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (N));
            B    : Buf;
            Got  : Ada.Streams.Stream_Element_Offset;
         begin
            Read (F, B, Got);
            for K in 1 .. N loop
               S (K) := Interpres.Byte (B (Ada.Streams.Stream_Element_Offset (K)));
            end loop;
         end;
      end if;
      Close (F);
      Interpres.VM.Run (S.all, Status, Message, Last);
      if Status /= Interpres.VM.Completed then
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Message (1 .. Last));
         Ada.Command_Line.Set_Exit_Status (1);
      end if;
   end;
end Run_JS;
