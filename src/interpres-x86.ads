--  An assembler for the few x86-64 instructions the JIT uses. It writes
--  into one buffer, given by its address; jumps go to labels, which may be
--  bound after the jumps to them. A full buffer or table sets Overflow and
--  nothing more is written.
with Interfaces; use Interfaces;
with System;

package Interpres.X86 with SPARK_Mode => Off is

   subtype Register is Natural range 0 .. 15;
   RAX : constant Register := 0;
   RCX : constant Register := 1;
   RDX : constant Register := 2;
   RBX : constant Register := 3;
   RSP : constant Register := 4;
   RBP : constant Register := 5;
   RSI : constant Register := 6;
   RDI : constant Register := 7;
   R8  : constant Register := 8;
   R9  : constant Register := 9;
   R10 : constant Register := 10;
   R11 : constant Register := 11;
   R12 : constant Register := 12;
   R13 : constant Register := 13;
   R14 : constant Register := 14;
   R15 : constant Register := 15;

   --  A register, or the memory at Base + Index + Disp.
   type Operand is record
      Is_Register : Boolean := False;
      Base        : Register := 0;     --  or the register itself
      Indexed     : Boolean := False;
      Index       : Register := 0;
      Disp        : Integer := 0;
   end record;
   function Reg (R : Register) return Operand is ((Is_Register => True, Base => R, others => <>));
   function Mem (Base : Register; Disp : Integer := 0) return Operand is
     ((Base => Base, Disp => Disp, others => <>));
   function Mem (Base, Index : Register; Disp : Integer) return Operand is
     ((Base => Base, Indexed => True, Index => Index, Disp => Disp, others => <>));
   function "+" (M : Operand; Offset : Integer) return Operand is ((M with delta Disp => M.Disp + Offset));

   --  The conditions, as the processor numbers them.
   type Condition is
     (Overflowed, Not_Overflowed, Below, Above_Equal, Equal, Not_Equal, Below_Equal, Above,
      Negative, Not_Negative, Parity, No_Parity, Less, Greater_Equal, Less_Equal, Greater);

   Max_Labels : constant := 200_000;
   subtype Label is Natural range 0 .. Max_Labels;    --  0: none

   Overflow : Boolean := False;

   --  Write from Start on, Size bytes at most; no labels.
   procedure Open (Start : System.Address; Size : Natural);
   function Written return Natural;

   function New_Label return Label;
   procedure Bind (L : Label);
   function Is_Bound (L : Label) return Boolean;
   function Offset_Of (L : Label) return Natural;      --  from Start
   --  Fill in the jumps: False when one goes to a label never bound.
   function Link return Boolean;

   --  The instruction Code (its bytes as one number: a prefix 66, F2 or F3
   --  first, then 0F, then the opcode) on R and M. Wide: 64 bits. R is the
   --  opcode's extension where it takes no register.
   procedure Put (Code : Unsigned_32; R : Register; M : Operand; Wide : Boolean := False);
   procedure Put_8 (Code : Unsigned_32; R : Register; M : Operand; Imm : Integer; Wide : Boolean := False);
   procedure Put_32 (Code : Unsigned_32; R : Register; M : Operand; Imm : Integer; Wide : Boolean := False);

   procedure Byte_Out (B : Unsigned_8);
   procedure Load_Constant (R : Register; V : Unsigned_64);    --  R := V
   procedure Jump (L : Label);
   procedure Jump_If (C : Condition; L : Label);

end Interpres.X86;
