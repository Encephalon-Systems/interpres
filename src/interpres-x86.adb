with System.Storage_Elements; use System.Storage_Elements;

package body Interpres.X86 is

   Start : System.Address := System.Null_Address;
   Room  : Natural := 0;
   Pos   : Natural := 0;

   Unbound : constant Integer := -1;
   Places  : array (1 .. Max_Labels) of Integer;
   Labels  : Natural := 0;

   --  The 32-bit distances to fill in: where each is, and its label.
   Max_Jumps : constant := 400_000;
   type Jump_Rec is record
      At_Pos : Natural;
      To     : Label;
   end record;
   Jumps      : array (1 .. Max_Jumps) of Jump_Rec;
   Jump_Count : Natural := 0;

   procedure Open (Start : System.Address; Size : Natural) is
   begin
      X86.Start := Start;
      Room := Size;
      Pos := 0;
      Labels := 0;
      Jump_Count := 0;
      Overflow := False;
   end Open;

   function Written return Natural is (Pos);

   procedure Byte_Out (B : Unsigned_8) is
   begin
      if Pos >= Room then
         Overflow := True;
         return;
      end if;
      declare
         Cell : Unsigned_8 with Import, Address => Start + Storage_Offset (Pos);
      begin
         Cell := B;
      end;
      Pos := Pos + 1;
   end Byte_Out;

   procedure Word_Out (V : Unsigned_64; Bytes : Positive) is
   begin
      for K in 0 .. Bytes - 1 loop
         Byte_Out (Unsigned_8 (Shift_Right (V, 8 * K) and 16#FF#));
      end loop;
   end Word_Out;

   --  V's low 32 bits, two's complement.
   function Bits (V : Integer) return Unsigned_64 is
     (if V >= 0 then Unsigned_64 (V) else 2**32 - Unsigned_64 (-Long_Long_Integer (V)));

   function New_Label return Label is
   begin
      if Labels = Max_Labels then
         Overflow := True;
         return Max_Labels;
      end if;
      Labels := Labels + 1;
      Places (Labels) := Unbound;
      return Labels;
   end New_Label;

   procedure Bind (L : Label) is
   begin
      Places (L) := Pos;
   end Bind;

   function Is_Bound (L : Label) return Boolean is (Places (L) /= Unbound);

   function Offset_Of (L : Label) return Natural is (Places (L));

   function Link return Boolean is
   begin
      for K in 1 .. Jump_Count loop
         declare
            J : Jump_Rec renames Jumps (K);
         begin
            if Places (J.To) = Unbound then
               return False;
            end if;
            declare
               V : constant Unsigned_64 := Bits (Places (J.To) - (J.At_Pos + 4));
            begin
               for B in 0 .. 3 loop
                  declare
                     Cell : Unsigned_8 with Import, Address => Start + Storage_Offset (J.At_Pos + B);
                  begin
                     Cell := Unsigned_8 (Shift_Right (V, 8 * B) and 16#FF#);
                  end;
               end loop;
            end;
         end;
      end loop;
      return True;
   end Link;

   procedure Put (Code : Unsigned_32; R : Register; M : Operand; Wide : Boolean := False) is
      C : Unsigned_32 := Code;
      P : constant Unsigned_32 := (if Code > 16#FFFF# then Shift_Right (Code, 16) else 0);
      --  A byte of SPL, BPL, SIL or DIL needs the prefix; they are not used.
      Rex : constant Natural := (if Wide then 8 else 0) + (if R >= 8 then 4 else 0)
        + (if M.Indexed and then M.Index >= 8 then 2 else 0) + (if M.Base >= 8 then 1 else 0);
      procedure Mod_RM (Md, Rm : Natural) is
      begin
         Byte_Out (Unsigned_8 (Md * 64 + (R mod 8) * 8 + Rm));
      end Mod_RM;
   begin
      if P /= 0 then
         Byte_Out (Unsigned_8 (P));
         C := C and 16#FFFF#;
      end if;
      if Rex /= 0 then
         Byte_Out (Unsigned_8 (16#40# + Rex));
      end if;
      if C > 16#FF# then
         Byte_Out (Unsigned_8 (Shift_Right (C, 8)));
      end if;
      Byte_Out (Unsigned_8 (C and 16#FF#));
      if M.Is_Register then
         Mod_RM (3, M.Base mod 8);
         return;
      end if;
      declare
         Needs_SIB : constant Boolean := M.Indexed or else M.Base mod 8 = 4;
         Md        : constant Natural :=
           (if M.Disp = 0 and then M.Base mod 8 /= 5 then 0 elsif M.Disp in -128 .. 127 then 1 else 2);
      begin
         Mod_RM (Md, (if Needs_SIB then 4 else M.Base mod 8));
         if Needs_SIB then
            --  Index 4 (without its high bit) means no index: RSP is never one.
            Byte_Out (Unsigned_8 ((if M.Indexed then (M.Index mod 8) * 8 else 4 * 8) + M.Base mod 8));
         end if;
         if Md = 1 then
            Word_Out (Bits (M.Disp), 1);
         elsif Md = 2 then
            Word_Out (Bits (M.Disp), 4);
         end if;
      end;
   end Put;

   procedure Put_8 (Code : Unsigned_32; R : Register; M : Operand; Imm : Integer; Wide : Boolean := False) is
   begin
      Put (Code, R, M, Wide);
      Word_Out (Bits (Imm), 1);
   end Put_8;

   procedure Put_32 (Code : Unsigned_32; R : Register; M : Operand; Imm : Integer; Wide : Boolean := False) is
   begin
      Put (Code, R, M, Wide);
      Word_Out (Bits (Imm), 4);
   end Put_32;

   procedure Load_Constant (R : Register; V : Unsigned_64) is
   begin
      if V < 2**32 then
         --  A 32-bit move clears the upper half.
         if R >= 8 then
            Byte_Out (16#41#);
         end if;
         Byte_Out (Unsigned_8 (16#B8# + R mod 8));
         Word_Out (V, 4);
      else
         Byte_Out (if R >= 8 then 16#49# else 16#48#);
         Byte_Out (Unsigned_8 (16#B8# + R mod 8));
         Word_Out (V, 8);
      end if;
   end Load_Constant;

   procedure Distance_To (L : Label) is
   begin
      if Jump_Count = Max_Jumps then
         Overflow := True;
         return;
      end if;
      Jump_Count := Jump_Count + 1;
      Jumps (Jump_Count) := (At_Pos => Pos, To => L);
      Word_Out (0, 4);
   end Distance_To;

   procedure Jump (L : Label) is
   begin
      Byte_Out (16#E9#);
      Distance_To (L);
   end Jump;

   procedure Jump_If (C : Condition; L : Label) is
   begin
      Byte_Out (16#0F#);
      Byte_Out (Unsigned_8 (16#80# + Condition'Pos (C)));
      Distance_To (L);
   end Jump_If;

end Interpres.X86;
