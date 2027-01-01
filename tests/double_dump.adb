--  double_dump: for each line of hex bit patterns on standard input,
--  "<bits> <image> <int32> <uint32>", and for pairs "a b" also a%b, a+b,
--  a*b, a/b, a**b, as V8 prints them (tests/doubles.js makes the same).
with Ada.Text_IO; use Ada.Text_IO;
with Interfaces; use Interfaces;
with Interpres.Numbers; use Interpres.Numbers;
with Interpres.Doubles; use Interpres.Doubles;

procedure Double_Dump is
   function Hex (S : String) return Double_Bits is
      V : Double_Bits := 0;
   begin
      for C of S loop
         V := V * 16 + Double_Bits (if C in '0' .. '9' then Character'Pos (C) - 48 else Character'Pos (C) - 87);
      end loop;
      return V;
   end Hex;
   function Img (X : Double_Bits) return String is
      S : String (1 .. 32);
      L : Natural;
   begin
      Image (X, S, L);
      return S (1 .. L);
   end Img;
begin
   while not End_Of_File loop
      declare
         Line : constant String := Get_Line;
         Sp   : Natural := 0;
      begin
         for I in Line'Range loop
            if Line (I) = ' ' then
               Sp := I;
            end if;
         end loop;
         if Sp = 0 then
            declare
               X : constant Double_Bits := Hex (Line);
            begin
               declare
                  A : constant String := Integer_32'Image (To_Int32 (X));
                  B : constant String := Unsigned_32'Image (To_Uint32 (X));
               begin
                  Put_Line (Img (X) & " " & (if A (A'First) = ' ' then A (A'First + 1 .. A'Last) else A)
                            & " " & B (B'First + 1 .. B'Last));
               end;
            end;
         else
            declare
               X : constant Double_Bits := Hex (Line (Line'First .. Sp - 1));
               Y : constant Double_Bits := Hex (Line (Sp + 1 .. Line'Last));
            begin
               Put_Line (Img (Remainder (X, Y)) & " " & Img (Add (X, Y)) & " " & Img (Multiply (X, Y)) & " "
                         & Img (Divide (X, Y)) & " " & Img (Power (X, Y)));
            end;
         end if;
      end;
   end loop;
end Double_Dump;
