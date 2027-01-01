--  lex_dump <source> <goals>: the tokens of <source>, a line each
--  ("kind first last", bytes from 1), each token lexed with the goal the
--  next line of <goals> names (D, R or T), as a parser would ask.
with Ada.Text_IO;            use Ada.Text_IO;
with Ada.Command_Line;       use Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Interpres;              use Interpres;
with Interpres.Lexer;        use Interpres.Lexer;

procedure Lex_Dump is
   Name : constant String := Argument (1);
   Size : constant Natural := Natural (Ada.Directories.Size (Name));
   type Text_Access is access Text;
   Src  : constant Text_Access := new Text'[1 .. Size => 0];
   F    : Ada.Streams.Stream_IO.File_Type;
   G    : File_Type;
   Pos  : Positive := 1;
   T    : Token;
begin
   Ada.Streams.Stream_IO.Open (F, Ada.Streams.Stream_IO.In_File, Name);
   Byte_Array'Read (Ada.Streams.Stream_IO.Stream (F), Src.all);
   Ada.Streams.Stream_IO.Close (F);
   Open (G, In_File, Argument (2));
   loop
      declare
         Goal_Char : constant String := (if End_Of_File (G) then "D" else Get_Line (G));
         Want      : constant Goal :=
           (if Goal_Char = "R" then Reg_Exp elsif Goal_Char = "T" then Template_Tail else Div);
         Next_Pos  : Positive;
      begin
         Next (Src.all, Pos, Want, T, Next_Pos);
         Put_Line (Token_Kind'Image (T.Kind) & T.First'Image & T.Last'Image
                   & (if T.Newline_Before then " nl" else ""));
         exit when T.Kind in End_Of_Input | Invalid;
         Pos := Next_Pos;
      end;
   end loop;
   Close (G);
end Lex_Dump;
