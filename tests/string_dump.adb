--  string_dump <source> <spans>: for each "first last" line of <spans>
--  (a string literal's bytes), its code units in hex, or its status.
with Ada.Text_IO;            use Ada.Text_IO;
with Ada.Command_Line;       use Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Interpres;              use Interpres;
with Interpres.Lexer;        use Interpres.Lexer;
with Interpres.Literals;     use Interpres.Literals;
with Interpres.UTF16;        use Interpres.UTF16;

procedure String_Dump is
   Name : constant String := Argument (1);
   Size : constant Natural := Natural (Ada.Directories.Size (Name));
   type Text_Access is access Text;
   Src  : constant Text_Access := new Text'[1 .. Size => 0];
   F    : Ada.Streams.Stream_IO.File_Type;
   G    : File_Type;
   Hex  : constant String := "0123456789abcdef";
begin
   Ada.Streams.Stream_IO.Open (F, Ada.Streams.Stream_IO.In_File, Name);
   Byte_Array'Read (Ada.Streams.Stream_IO.Stream (F), Src.all);
   Ada.Streams.Stream_IO.Close (F);
   Open (G, In_File, Argument (2));
   while not End_Of_File (G) loop
      declare
         Line  : constant String := Get_Line (G);
         Sp    : Natural := 0;
      begin
         for K in Line'Range loop
            if Line (K) = ' ' then
               Sp := K;
            end if;
         end loop;
         declare
            First  : constant Positive := Positive'Value (Line (Line'First .. Sp - 1));
            Last   : constant Positive := Positive'Value (Line (Sp + 1 .. Line'Last));
            U      : Unit_Array (1 .. Last - First + 1);
            Count  : Natural;
            Legacy : Boolean;
            R      : Literal_Status;
         begin
            String_Value (Src.all, First, Last, U, Count, Legacy, R);
            if R /= Ok then
               Put_Line (Literal_Status'Image (R));
            else
               for K in 1 .. Count loop
                  declare
                     V : constant Natural := Natural (U (K));
                  begin
                     Put (Hex (V / 4096 + 1) & Hex (V / 256 mod 16 + 1) & Hex (V / 16 mod 16 + 1) & Hex (V mod 16 + 1));
                  end;
               end loop;
               New_Line;
            end if;
         end;
      end;
   end loop;
   Close (G);
end String_Dump;
