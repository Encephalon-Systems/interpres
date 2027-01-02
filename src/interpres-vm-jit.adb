with System; use System;
with Interpres.X86; use Interpres.X86;

--  A baseline compiler to x86-64, one function at a time.
--
--  How it stays right: the code never calls anything. Each instruction
--  first tests all that its quick way needs, and writes nothing until every
--  test has passed. When one fails, the machine goes back to exactly the
--  state the interpreter has before that instruction (a "stub" puts back
--  what was only in registers) and leaves: the interpreter does the
--  instruction, and comes back in at the next entry. An instruction with no
--  quick way here always leaves.
--
--  Registers, all through the code:
--    R12  the address of the frame's register 0 in Stack
--    R13  the address of the top of the stack, as it was at Origin
--    RBP  the address of the frame in Frames
--    R14  the context's number
--    RBX, R15, R11, RDI, R9  the addresses of element 0 of H.Slots,
--         H.Objects, H.Contexts, Caches and Stack
--    R10  the address of State
--  RAX, RCX, RDX, RSI, R8, XMM0 and XMM1 are free within an instruction
--  (Store_Value uses R8). XMM2 .. XMM15 hold numbers; one is never changed
--  while anything refers to it.
separate (Interpres.VM)
package body Jit is
   pragma Unsuppress (All_Checks);

   ------------------------------------------------------------------------
   --  The machine's side: memory, and the way in and out
   ------------------------------------------------------------------------

   --  What goes in and out with the code.
   type State_Rec is record
      Top         : Unsigned_64 := 0;
      Registers   : Unsigned_64 := 0;
      Frame_At    : Unsigned_64 := 0;
      Context     : Unsigned_64 := 0;
      Entry_Frame : Unsigned_64 := 0;     --  the frame whose return leaves Execute
      Last_Frame  : Unsigned_64 := 0;
      Last_Top    : Unsigned_64 := 0;     --  the last place in Stack a call may use
   end record with Convention => C;
   State : aliased State_Rec;
   S_Top         : constant := 0;
   S_Registers   : constant := 8;
   S_Frame_At    : constant := 16;
   S_Context     : constant := 24;
   S_Entry_Frame : constant := 32;
   S_Last_Frame  : constant := 40;
   S_Last_Top    : constant := 48;

   Region_Size : constant := 2**26;
   Region      : System.Address := Null_Address;
   Used        : Natural := 0;          --  bytes of it
   Leave_At    : Natural := 0;          --  where the way out is

   --  The code for the entry at an instruction (an offset; 0: none), and how
   --  often the code left at it.
   Native   : array (1 .. Max_Code) of Unsigned_32;
   Exits    : array (1 .. Max_Code) of Unsigned_16;
   pragma Suppress_Initialization (Native);
   pragma Suppress_Initialization (Exits);

   --  Calls and loop turns before compiling (1 when INTERPRES_JIT is
   --  "stress", for the tests: then everything is compiled).
   Hot        : Positive := 400;
   Retry_At   : constant := 300;        --  exits at one place before compiling again
   Give_Up_At : constant := 600;        --  ... before leaving it to the interpreter
   Max_Tries  : constant := 24;         --  compilations of one function
   type Heat_Rec is record
      Count : Natural := 0;
      Tries : Natural := 0;
      Entry_Point : Unsigned_64 := 0;     --  the address of its code for a call, or 0
   end record;
   Heat : array (0 .. Max_Functions) of Heat_Rec;
   pragma Suppress_Initialization (Heat);      --  these large tables start as zero pages

   function C_Mmap (Hint : System.Address; Length : Unsigned_64; Protection, Flags, File : Integer;
                    Offset : Unsigned_64) return System.Address
   with Import, Convention => C, External_Name => "mmap";
   function C_Mprotect (At_Address : System.Address; Length : Unsigned_64; Protection : Integer) return Integer
   with Import, Convention => C, External_Name => "mprotect";
   Read_Write   : constant := 3;
   Read_Execute : constant := 5;
   Private_Anonymous : constant := 16#22#;

   function To_Word is new Ada.Unchecked_Conversion (System.Address, Unsigned_64);
   function To_Address is new Ada.Unchecked_Conversion (Unsigned_64, System.Address);

   type Code_Entry is access function (S : System.Address; Target : System.Address) return Integer
   with Convention => C;
   function To_Code is new Ada.Unchecked_Conversion (System.Address, Code_Entry);

   ------------------------------------------------------------------------
   --  The layout of the engine's tables
   ------------------------------------------------------------------------

   Value_Size   : constant := 16;
   Payload      : constant := 8;        --  a Value's P; its Kind is at 0
   Object_Size  : constant Natural := Object_Table'Component_Size / 8;
   Context_Size : constant Natural := Context_Table'Component_Size / 8;
   Cache_Size   : constant Natural := Cache_Table'Component_Size / 8;
   Shape_Size   : constant Natural := Shape_Table'Component_Size / 8;
   String_Size  : constant Natural := String_Table'Component_Size / 8;
   Frame_Size   : constant Natural := Frame_Array'Component_Size / 8;

   An_Object  : Object;
   A_Context  : Interpres.Heap.Context;
   A_Cache    : Cache;
   A_Shape    : Shape;
   A_String   : String_Entry;
   A_Frame    : Frame;
   A_Value    : Value;

   --  The address element 0 of a table would have.
   function Zeroth (First : System.Address; Size : Natural) return Unsigned_64 is
     (To_Word (First) - Unsigned_64 (Size));

   function K_Pos (K : Value_Kind) return Natural is (Value_Kind'Pos (K));

   ------------------------------------------------------------------------
   --  The function being compiled
   ------------------------------------------------------------------------

   Abandon : exception;

   Max_Length : constant := 16_384;     --  a longer function is not compiled
   First_PC   : Natural := 1;
   Last_PC    : Natural := 0;
   At_PC      : Natural := 1;           --  the instruction

   Target : array (0 .. Max_Length) of Boolean;      --  code may come here from elsewhere
   Spot   : array (0 .. Max_Length) of Label;

   --  The operand stack, as far as this block knows it. An entry's home is
   --  its place in Stack; the top's home is Depth above the stack's top at
   --  the block's start.
   type Place_Kind is (In_Home, In_Local, In_Xmm, Fixed);
   type Item is record
      Place  : Place_Kind := In_Home;
      Number : Boolean := False;        --  known to be a number
      Saved  : Boolean := False;        --  its home holds it too
      R      : Natural := 0;            --  the local or the register
      V      : Value;                   --  when Fixed
      D      : Integer := 0;            --  its home
   end record;
   Max_Items : constant := 48;
   type Item_Array is array (1 .. Max_Items) of Item;
   Items  : Item_Array;
   Count  : Natural := 0;
   Depth  : Integer := 0;
   Origin : Integer := 0;               --  the depth R13 points to

   --  ... as it was before the instruction.
   Old_Items : Item_Array;
   Old_Count : Natural := 0;
   Old_Depth : Integer := 0;

   --  What is known of the locals and the number registers.
   Max_Known : constant := 255;
   Unknown   : constant Integer := -1;
   Known     : array (0 .. Max_Known) of Integer := [others => Unknown];   --  a kind's position
   subtype Pool is Natural range 2 .. 15;
   Local_Of  : array (Pool) of Integer := [others => Unknown];   --  the local it equals
   Has_Const : array (Pool) of Boolean := [others => False];
   Const_Of  : array (Pool) of Unsigned_64 := [others => 0];
   Pinned    : array (Pool) of Boolean := [others => False];     --  in use by this instruction

   --  The ways out.
   type Stub_Rec is record
      At_Label : Label := 0;
      PC       : Natural := 0;
      First    : Positive := 1;         --  its items, in Stub_Items
      Count    : Natural := 0;
      Rise     : Integer := 0;          --  the stack's top over R13
      Origin   : Integer := 0;
   end record;
   Max_Stubs      : constant := 50_000;
   Max_Stub_Items : constant := 200_000;
   Stubs      : array (1 .. Max_Stubs) of Stub_Rec;
   pragma Suppress_Initialization (Stubs);
   Stub_Count : Natural := 0;
   Stub_Items : array (1 .. Max_Stub_Items) of Item;
   pragma Suppress_Initialization (Stub_Items);
   Stub_Item_Count : Natural := 0;
   Stub_Here  : Label := 0;             --  the instruction's own, when it has one
   Stub_Origin : Integer := 0;

   ------------------------------------------------------------------------
   --  Small pieces of code
   ------------------------------------------------------------------------

   procedure Move (To : Register; From : Operand; Wide : Boolean := True) is
   begin
      Put (16#8B#, To, From, Wide);
   end Move;
   procedure Store (To : Operand; From : Register; Wide : Boolean := True) is
   begin
      Put (16#89#, From, To, Wide);
   end Store;
   procedure Load_Byte (To : Register; From : Operand) is
   begin
      Put (16#0FB6#, To, From);
   end Load_Byte;
   procedure Store_Byte (To : Operand; B : Natural) is
   begin
      Put_8 (16#C6#, 0, To, B);
   end Store_Byte;
   procedure Store_Word (To : Operand; V : Integer) is
   begin
      Put_32 (16#C7#, 0, To, V);
   end Store_Word;
   procedure Compare_Byte (M : Operand; B : Natural) is
   begin
      Put_8 (16#80#, 7, M, B);
   end Compare_Byte;
   procedure Compare (R : Register; M : Operand; Wide : Boolean := False) is
   begin
      Put (16#3B#, R, M, Wide);
   end Compare;
   procedure Compare_Constant (R : Register; V : Integer; Wide : Boolean := False) is
   begin
      Put_32 (16#81#, 7, Reg (R), V, Wide);
   end Compare_Constant;
   procedure Add_Constant (R : Register; V : Integer) is
   begin
      Put_32 (16#81#, 0, Reg (R), V, True);
   end Add_Constant;
   procedure Plus (R : Register; M : Operand; Wide : Boolean := False) is
   begin
      Put (16#03#, R, M, Wide);
   end Plus;
   procedure Address_Of (R : Register; M : Operand) is
   begin
      Put (16#8D#, R, M, True);
   end Address_Of;
   procedure Test (R : Register; Wide : Boolean := False) is
   begin
      Put (16#85#, R, Reg (R), Wide);
   end Test;
   procedure Times (R : Register; N : Integer) is
   begin
      Put_32 (16#69#, R, Reg (R), N, True);
   end Times;
   procedure Shift_Left_By (R : Register; N : Natural) is
   begin
      Put_8 (16#C1#, 4, Reg (R), N, True);
   end Shift_Left_By;
   procedure Shift_Right_By (R : Register; N : Natural) is
   begin
      Put_8 (16#C1#, 5, Reg (R), N, True);
   end Shift_Right_By;

   Load_Double    : constant := 16#F20F10#;
   Store_Double   : constant := 16#F20F11#;
   Add_Double     : constant := 16#F20F58#;
   Mul_Double     : constant := 16#F20F59#;
   Sub_Double     : constant := 16#F20F5C#;
   Div_Double     : constant := 16#F20F5E#;
   Copy_Double    : constant := 16#0F28#;
   Clear_Double   : constant := 16#0F57#;       --  XORPS
   Compare_Double : constant := 16#660F2E#;     --  UCOMISD
   Truncate       : constant := 16#F20F2C#;     --  CVTTSD2SI
   From_Int       : constant := 16#F20F2A#;     --  CVTSI2SD
   From_Bits      : constant := 16#660F6E#;     --  MOVQ to an XMM register
   To_Bits_Of     : constant := 16#660F7E#;     --  MOVQ from one

   --  X := the integer in R (which has all 64 bits, or is sign-extended).
   procedure Convert (X : Register; R : Register; Wide : Boolean := True) is
   begin
      Put (Clear_Double, X, Reg (X));
      Put (From_Int, X, Reg (R), Wide);
   end Convert;

   ------------------------------------------------------------------------
   --  Where things are
   ------------------------------------------------------------------------

   function Home (D : Integer) return Operand is (Mem (R13, (D - Origin) * Value_Size));
   function Local (R : Natural) return Operand is (Mem (R12, R * Value_Size));
   function Cache_At (C : Natural) return Operand is (Mem (RDI, C * Cache_Size));
   --  One of the heap's counts, which are just before H.Slots (RBX).
   function Near (A : System.Address) return Operand is
     (Mem (RBX, -Integer (Zeroth (H.Slots'Address, Value_Size) - To_Word (A))));
   function Known_Kind (R : Natural) return Integer is (if R <= Max_Known then Known (R) else Unknown);

   function Place_Of (E : Item) return Operand is
     (case E.Place is
         when In_Home => Home (E.D),
         when In_Local => Local (E.R),
         when others => raise Abandon);

   --  To := E (To: where a Value's kind goes).
   procedure Store_Value (To : Operand; E : Item; Kind_Too : Boolean := True) is
   begin
      case E.Place is
         when In_Home | In_Local =>
            if E.Number then
               if Kind_Too then
                  Store_Byte (To, K_Pos (Number_Value));
               end if;
            else
               Load_Byte (R8, Place_Of (E));
               Put (16#88#, R8, To);
            end if;
            Move (R8, Place_Of (E) + Payload);
            Store (To + Payload, R8);
         when In_Xmm =>
            if Kind_Too then
               Store_Byte (To, K_Pos (Number_Value));
            end if;
            Put (Store_Double, E.R, To + Payload);
         when Fixed =>
            if Kind_Too then
               Store_Byte (To, K_Pos (E.V.Kind));
            end if;
            if E.V.P < 2**31 then
               Put_32 (16#C7#, 0, To + Payload, Integer (E.V.P), True);
            else
               Load_Constant (R8, E.V.P);
               Store (To + Payload, R8);
            end if;
      end case;
   end Store_Value;

   --  E at its home.
   procedure Save (E : in out Item) is
   begin
      if E.Place /= In_Home and then not E.Saved then
         Store_Value (Home (E.D), E);
         E.Saved := True;
      end if;
   end Save;

   procedure Save_All is
   begin
      for K in 1 .. Count loop
         Save (Items (K));
      end loop;
   end Save_All;

   --  Everything at home and R13 at the top: as at a block's start.
   procedure Settle is
   begin
      Save_All;
      if Depth /= Origin then
         Address_Of (R13, Mem (R13, (Depth - Origin) * Value_Size));
         Origin := Depth;
      end if;
   end Settle;

   procedure Forget is
   begin
      Count := 0;
      Depth := 0;
      Origin := 0;
      Old_Count := 0;
      Known := [others => Unknown];
      Local_Of := [others => Unknown];
      Has_Const := [others => False];
      Pinned := [others => False];
   end Forget;

   ------------------------------------------------------------------------
   --  The stack
   ------------------------------------------------------------------------

   procedure Push (E : Item) is
   begin
      if Count = Max_Items then
         raise Abandon;
      end if;
      Depth := Depth + 1;
      Count := Count + 1;
      Items (Count) := E;
      Items (Count).D := Depth;
      Items (Count).Saved := False;
   end Push;
   procedure Push_Home (Number : Boolean := False) is      --  its home already holds it
   begin
      Push ((Place => In_Home, Number => Number, others => <>));
   end Push_Home;
   procedure Push_Xmm (X : Pool) is
   begin
      Push ((Place => In_Xmm, Number => True, R => X, others => <>));
   end Push_Xmm;
   procedure Push_Fixed (V : Value) is
   begin
      Push ((Place => Fixed, Number => V.Kind = Number_Value, V => V, others => <>));
   end Push_Fixed;

   function Pop return Item is
      E : Item;
   begin
      if Count = 0 then
         E := (Place => In_Home, D => Depth, others => <>);
      else
         E := Items (Count);
         Count := Count - 1;
      end if;
      Depth := Depth - 1;
      return E;
   end Pop;

   --  The entry K under the top, left there.
   function Peek (K : Natural := 0) return Item is
     (if K < Count then Items (Count - K) else (Place => In_Home, D => Depth - K, others => <>));

   procedure Drop (N : Natural := 1) is
      Ignored : Item;
   begin
      for K in 1 .. N loop
         Ignored := Pop;
      end loop;
   end Drop;

   --  Push E again, which stays where it is: the value itself is copied only
   --  from a home.
   procedure Push_Again (E : Item) is
   begin
      if E.Place = In_Home then
         Store_Value (Home (Depth + 1), E);
         Push_Home (E.Number);
      else
         Push (E);
      end if;
   end Push_Again;

   ------------------------------------------------------------------------
   --  Number registers
   ------------------------------------------------------------------------

   function In_Use (X : Pool) return Boolean is
     (Pinned (X)
      or else (for some K in 1 .. Count => Items (K).Place = In_Xmm and then Items (K).R = X)
      or else (for some K in 1 .. Old_Count => Old_Items (K).Place = In_Xmm and then Old_Items (K).R = X));

   function New_Xmm return Pool is
   begin
      for Spare in reverse Boolean loop
         --  First one that nothing remembers, then any that is not in use.
         for X in Pool loop
            if (not Spare or else (Local_Of (X) = Unknown and then not Has_Const (X))) and then not In_Use (X) then
               Local_Of (X) := Unknown;
               Has_Const (X) := False;
               Pinned (X) := True;
               return X;
            end if;
         end loop;
      end loop;
      raise Abandon;
   end New_Xmm;

   --  E, a number (tested), in a register.
   function In_Register (E : Item) return Pool is
      X : Pool;
   begin
      case E.Place is
         when In_Xmm =>
            Pinned (E.R) := True;
            return E.R;
         when Fixed =>
            for Y in Pool loop
               if Has_Const (Y) and then Const_Of (Y) = E.V.P then
                  Pinned (Y) := True;
                  return Y;
               end if;
            end loop;
            X := New_Xmm;
            if E.V.P = 0 then
               Put (Clear_Double, X, Reg (X));
            else
               Load_Constant (RAX, E.V.P);
               Put (From_Bits, X, Reg (RAX), True);
            end if;
            Has_Const (X) := True;
            Const_Of (X) := E.V.P;
            return X;
         when In_Local =>
            for Y in Pool loop
               if Local_Of (Y) = E.R then
                  Pinned (Y) := True;
                  return Y;
               end if;
            end loop;
            X := New_Xmm;
            Put (Load_Double, X, Local (E.R) + Payload);
            Local_Of (X) := E.R;
            return X;
         when In_Home =>
            X := New_Xmm;
            Put (Load_Double, X, Home (E.D) + Payload);
            return X;
      end case;
   end In_Register;

   ------------------------------------------------------------------------
   --  The ways out
   ------------------------------------------------------------------------

   --  The label of the stub that undoes this instruction's start.
   function Way_Out return Label is
   begin
      if Stub_Here = 0 or else Stub_Origin /= Origin then
         if Stub_Count = Max_Stubs or else Stub_Item_Count + Old_Count > Max_Stub_Items then
            raise Abandon;
         end if;
         Stub_Here := New_Label;
         Stub_Origin := Origin;
         Stub_Count := Stub_Count + 1;
         Stubs (Stub_Count) := (At_Label => Stub_Here, PC => At_PC, First => Stub_Item_Count + 1, Count => Old_Count,
                                Rise => Old_Depth - Origin, Origin => Origin);
         for K in 1 .. Old_Count loop
            Stub_Items (Stub_Item_Count + K) := Old_Items (K);
         end loop;
         Stub_Item_Count := Stub_Item_Count + Old_Count;
      end if;
      return Stub_Here;
   end Way_Out;

   procedure Leave_If (C : Condition) is
   begin
      Jump_If (C, Way_Out);
   end Leave_If;

   procedure Leave_Now (PC : Natural) is      --  the state is settled
   begin
      Load_Constant (RAX, Unsigned_64 (PC));
      Jump (1);
   end Leave_Now;

   procedure Write_Stubs is
   begin
      for S of Stubs (1 .. Stub_Count) loop
         Bind (S.At_Label);
         Origin := S.Origin;
         for E of Stub_Items (S.First .. S.First + S.Count - 1) loop
            if E.Place /= In_Home and then not E.Saved then
               Store_Value (Home (E.D), E);
            end if;
         end loop;
         if S.Rise /= 0 then
            Address_Of (R13, Mem (R13, S.Rise * Value_Size));
         end if;
         Leave_Now (S.PC);
      end loop;
   end Write_Stubs;

   --  Leave unless E is of kind K.
   procedure Need (E : Item; K : Value_Kind) is
   begin
      if K = Number_Value and then E.Number then
         return;
      end if;
      case E.Place is
         when In_Xmm =>
            Jump (Way_Out);
         when Fixed =>
            if E.V.Kind /= K then
               Jump (Way_Out);
            end if;
         when In_Home =>
            Compare_Byte (Home (E.D), K_Pos (K));
            Leave_If (Not_Equal);
         when In_Local =>
            if Known_Kind (E.R) /= K_Pos (K) then
               Compare_Byte (Local (E.R), K_Pos (K));
               Leave_If (Not_Equal);
               if E.R <= Max_Known then
                  Known (E.R) := K_Pos (K);
               end if;
            end if;
      end case;
   end Need;

   procedure Load_Kind (R : Register; E : Item) is
   begin
      if E.Place in In_Xmm | Fixed then
         Load_Constant (R, Unsigned_64 (K_Pos (if E.Place = Fixed then E.V.Kind else Number_Value)));
      else
         Load_Byte (R, Place_Of (E));
      end if;
   end Load_Kind;

   procedure Load_Payload (R : Register; E : Item) is
   begin
      case E.Place is
         when In_Xmm =>
            Put (To_Bits_Of, E.R, Reg (R), True);
         when Fixed =>
            Load_Constant (R, E.V.P);
         when others =>
            Move (R, Place_Of (E) + Payload);
      end case;
   end Load_Payload;

   --  R: the address of the object E; leaves when E is none.
   procedure Need_Object (R : Register; E : Item) is
   begin
      Need (E, Object_Value);
      Load_Payload (R, E);
      Times (R, Object_Size);
      Plus (R, Reg (R15), True);
   end Need_Object;

   --  The value in H.Slots at the number in R (which is changed) becomes the
   --  stack's new top; leaves when it is Empty. Popped: how many of the
   --  instruction's operands go first. Uses RCX, RDX.
   procedure Push_Slot (R : Register; Popped : Natural) is
   begin
      Shift_Left_By (R, 4);
      Load_Byte (RCX, Mem (RBX, R, 0));
      Compare_Constant (RCX, K_Pos (Empty));
      Leave_If (Equal);
      Move (RDX, Mem (RBX, R, Payload));
      Drop (Popped);
      Put (16#88#, RCX, Home (Depth + 1));
      Store (Home (Depth + 1) + Payload, RDX);
      Push_Home;
   end Push_Slot;

   ------------------------------------------------------------------------
   --  Conditions
   ------------------------------------------------------------------------

   function Spot_Of (PC : Integer) return Label is
     (if PC in First_PC .. Last_PC and then Target (PC - First_PC) then Spot (PC - First_PC) else raise Abandon);

   --  Who reads a condition: the jump that follows, perhaps after some Nots,
   --  or the stack.
   type Reader is record
      To_Stack : Boolean := True;
      If_True  : Label := 0;            --  where the code of the condition goes
      If_False : Label := 0;
      Negated  : Boolean := False;
      Onward   : Label := 0;            --  the one of them that is just after
   end record;

   --  The operands are popped (and still where they were). Every test that
   --  can be made before this should be: what follows is the jump's.
   procedure Find_Reader (Next : in out Natural; Rd : out Reader) is
      P   : Natural := Next;
      Neg : Boolean := False;
   begin
      Rd := (others => <>);
      while P <= Last_PC and then not Target (P - First_PC) and then Pg.Code (P).Code = Op_Not loop
         Neg := not Neg;
         P := P + 1;
      end loop;
      if P <= Last_PC and then not Target (P - First_PC) and then Pg.Code (P).Code in Jump_If_False | Jump_If_True then
         Rd.To_Stack := False;
         Rd.Onward := New_Label;
         if (Pg.Code (P).Code = Jump_If_True) /= Neg then
            Rd.If_True := Spot_Of (Pg.Code (P).A);
            Rd.If_False := Rd.Onward;
         else
            Rd.If_False := Spot_Of (Pg.Code (P).A);
            Rd.If_True := Rd.Onward;
         end if;
         Settle;
      else
         Rd.Negated := Neg;
         Rd.If_True := New_Label;
         Rd.If_False := New_Label;
      end if;
      Next := (if Rd.To_Stack then P else P + 1);
   end Find_Reader;

   --  The condition's code is done; it falls through when true.
   procedure Answer (Rd : Reader) is
      Done : Label;
   begin
      if not Rd.To_Stack then
         if Rd.If_True /= Rd.Onward then
            Jump (Rd.If_True);
         end if;
         Bind (Rd.Onward);
         return;
      end if;
      Done := New_Label;
      Bind (Rd.If_True);
      Store_Value (Home (Depth + 1), (Place => Fixed, V => Bool (not Rd.Negated), others => <>));
      Jump (Done);
      Bind (Rd.If_False);
      Store_Value (Home (Depth + 1), (Place => Fixed, V => Bool (Rd.Negated), others => <>));
      Bind (Done);
      Push_Home;
   end Answer;

   --  Go to If_True or If_False as the number X is not, or is, 0 or NaN.
   procedure Number_Truth (X : Register; If_False : Label) is
   begin
      Put (Clear_Double, 0, Reg (0));
      Put (Compare_Double, X, Reg (0));
      Jump_If (Parity, If_False);
      Jump_If (Equal, If_False);
   end Number_Truth;

   --  The truth of E: falls through when true. Uses RAX, RCX, RDX.
   procedure Truth_Of (E : Item; If_True, If_False : Label) is
      Not_Boolean : Label;
      Not_String  : Label;
   begin
      if E.Place = Fixed and then not E.Number and then E.V.Kind in Undefined | Null_Kind | Boolean_Value then
         if E.V.P = 0 then
            Jump (If_False);
         end if;
      elsif E.Number then
         Number_Truth (In_Register (E), If_False);
      else
         Not_Boolean := New_Label;
         Not_String := New_Label;
         Load_Kind (RAX, E);
         Load_Payload (RCX, E);
         Compare_Constant (RAX, K_Pos (Boolean_Value));
         Jump_If (Not_Equal, Not_Boolean);
         Test (RCX, True);
         Jump_If (Equal, If_False);
         Jump (If_True);
         Bind (Not_Boolean);
         Compare_Constant (RAX, K_Pos (Object_Value));
         Jump_If (Equal, If_True);
         Compare_Constant (RAX, K_Pos (Null_Kind));
         Jump_If (Below_Equal, If_False);
         Compare_Constant (RAX, K_Pos (String_Value));
         Jump_If (Not_Equal, Not_String);
         Times (RCX, String_Size);
         Load_Constant (RDX, Zeroth (H.Strings'Address, String_Size));
         Put_32 (16#81#, 7, Mem (RDX, RCX, A_String.Length'Position), 0);
         Jump_If (Equal, If_False);
         Jump (If_True);
         Bind (Not_String);
         Compare_Constant (RAX, K_Pos (Number_Value));
         Leave_If (Not_Equal);
         Put (From_Bits, 1, Reg (RCX), True);
         Number_Truth (1, If_False);
      end if;
   end Truth_Of;

   --  A and B, both numbers, compared by O: falls through when it holds.
   procedure Compare_Numbers (O : Op; A, B : Register; If_True, If_False : Label) is
   begin
      case O is
         when Lt =>
            Put (Compare_Double, B, Reg (A));
            Jump_If (Below_Equal, If_False);
         when Gt =>
            Put (Compare_Double, A, Reg (B));
            Jump_If (Below_Equal, If_False);
         when Le =>
            Put (Compare_Double, B, Reg (A));
            Jump_If (Below, If_False);
         when Ge =>
            Put (Compare_Double, A, Reg (B));
            Jump_If (Below, If_False);
         when Eq | Strict_Eq =>
            Put (Compare_Double, A, Reg (B));
            Jump_If (Parity, If_False);
            Jump_If (Not_Equal, If_False);
         when Ne | Strict_Ne =>
            Put (Compare_Double, A, Reg (B));
            Jump_If (Parity, If_True);
            Jump_If (Equal, If_False);
         when others =>
            raise Abandon;
      end case;
   end Compare_Numbers;

   --  E is null or undefined (or Empty): falls through when it is.
   procedure Nullish_Of (E : Item; If_True, If_False : Label) is
   begin
      Load_Kind (RAX, E);
      Compare_Constant (RAX, K_Pos (Null_Kind));
      Jump_If (Below_Equal, If_True);
      Compare_Constant (RAX, K_Pos (Empty));
      Jump_If (Not_Equal, If_False);
   end Nullish_Of;

   procedure Comparison (O : Op; Next : in out Natural) is
      B  : constant Item := Peek (0);
      A  : constant Item := Peek (1);
      Rd : Reader;
      XA, XB : Pool;
      function Nullish (E : Item) return Boolean is
        (E.Place = Fixed and then E.V.Kind in Undefined | Null_Kind);
   begin
      if O in Lt | Gt | Le | Ge or else A.Number or else B.Number then
         --  A number here and something else there is the interpreter's.
         Need (A, Number_Value);
         Need (B, Number_Value);
         XA := In_Register (A);
         XB := In_Register (B);
         Drop (2);
         Find_Reader (Next, Rd);
         Compare_Numbers (O, XA, XB, Rd.If_True, Rd.If_False);
         Answer (Rd);
      elsif O in Eq | Ne then
         if not Nullish (B) then
            Need (A, Number_Value);
            Need (B, Number_Value);
            XA := In_Register (A);
            XB := In_Register (B);
            Drop (2);
            Find_Reader (Next, Rd);
            Compare_Numbers (O, XA, XB, Rd.If_True, Rd.If_False);
         else
            Drop (2);
            Find_Reader (Next, Rd);
            if O = Eq then
               Nullish_Of (A, Rd.If_True, Rd.If_False);
            else
               declare
                  Is_So : constant Label := New_Label;
               begin
                  Nullish_Of (A, Is_So, Rd.If_True);
                  Bind (Is_So);
                  Jump (Rd.If_False);
               end;
            end if;
         end if;
         Answer (Rd);
      else
         --  === of any two: by kind and payload, but for numbers, and for
         --  strings of two different numbers (two atoms are then unlike).
         Drop (2);
         Find_Reader (Next, Rd);
         declare
            Same     : constant Label := (if O = Strict_Eq then Rd.If_True else Rd.If_False);
            Unlike   : constant Label := (if O = Strict_Eq then Rd.If_False else Rd.If_True);
            Not_Number : constant Label := New_Label;
         begin
            Load_Kind (RAX, A);
            Load_Kind (RCX, B);
            Compare_Constant (RAX, K_Pos (BigInt_Value));
            Leave_If (Above_Equal);           --  a BigInt, or Empty
            Compare_Constant (RCX, K_Pos (BigInt_Value));
            Leave_If (Above_Equal);
            Compare (RAX, Reg (RCX));
            Jump_If (Not_Equal, Unlike);
            Load_Payload (RCX, A);
            Load_Payload (RDX, B);
            Compare_Constant (RAX, K_Pos (Number_Value));
            Jump_If (Not_Equal, Not_Number);
            Put (From_Bits, 0, Reg (RCX), True);
            Put (From_Bits, 1, Reg (RDX), True);
            Put (Compare_Double, 0, Reg (1));
            Jump_If (Parity, Unlike);
            Jump_If (Equal, Same);
            Jump (Unlike);
            Bind (Not_Number);
            Compare (RCX, Reg (RDX), True);
            Jump_If (Equal, Same);
            Compare_Constant (RAX, K_Pos (String_Value));
            Jump_If (Not_Equal, Unlike);
            Times (RCX, String_Size);
            Times (RDX, String_Size);
            Load_Constant (RAX, Zeroth (H.Strings'Address, String_Size));
            Compare_Byte (Mem (RAX, RCX, A_String.Interned'Position), 0);
            Leave_If (Equal);
            Compare_Byte (Mem (RAX, RDX, A_String.Interned'Position), 0);
            Leave_If (Equal);
            Jump (Unlike);
         end;
         Answer (Rd);
      end if;
   end Comparison;

   ------------------------------------------------------------------------
   --  Arithmetic
   ------------------------------------------------------------------------

   procedure Arithmetic (O : Op) is
      B : constant Item := Peek (0);
      A : constant Item := Peek (1);
      X, Y, Z : Pool;
   begin
      Need (A, Number_Value);
      Need (B, Number_Value);
      X := In_Register (A);
      Y := In_Register (B);
      if O = Div then
         Put (Clear_Double, 0, Reg (0));
         Put (Compare_Double, Y, Reg (0));
         Leave_If (Equal);                 --  0, or NaN
      end if;
      Z := New_Xmm;
      Put (Copy_Double, Z, Reg (X));
      Put ((case O is
               when Add => Add_Double, when Sub => Sub_Double, when Mul => Mul_Double, when others => Div_Double),
           Z, Reg (Y));
      Drop (2);
      Push_Xmm (Z);
   end Arithmetic;

   --  R: the integer in X; leaves when X is not a whole number (or does not
   --  fit 64 bits).
   procedure Whole (R : Register; X : Register) is
   begin
      Put (Truncate, R, Reg (X), True);
      Convert (0, R);
      Put (Compare_Double, 0, Reg (X));
      Leave_If (Not_Equal);
      Leave_If (Parity);
   end Whole;

   procedure Remainder is
      B : constant Item := Peek (0);
      A : constant Item := Peek (1);
      X, Y, Z : Pool;
      Long_Way : constant Label := New_Label;
      Done     : constant Label := New_Label;
   begin
      Need (A, Number_Value);
      Need (B, Number_Value);
      X := In_Register (A);
      Y := In_Register (B);
      Put (To_Bits_Of, X, Reg (RAX), True);
      Test (RAX, True);
      Leave_If (Negative);                 --  its result may be -0
      Whole (RAX, X);
      Whole (RCX, Y);
      Test (RCX, True);
      Leave_If (Less_Equal);
      Move (RDX, Reg (RAX));
      Put (16#0B#, RDX, Reg (RCX), True);          --  OR
      Shift_Right_By (RDX, 32);
      Jump_If (Not_Equal, Long_Way);
      --  Both are under 2**32: the short division. RDX is 0.
      Put (16#F7#, 6, Reg (RCX));
      Jump (Done);
      Bind (Long_Way);
      Put (16#33#, RDX, Reg (RDX));
      Put (16#F7#, 6, Reg (RCX), True);
      Bind (Done);
      Z := New_Xmm;
      Convert (Z, RDX);
      Drop (2);
      Push_Xmm (Z);
   end Remainder;

   --  R: ToInt32 of E in its low half (the high half is anything).
   procedure Word_From (R : Register; E : Item) is
   begin
      if E.Place = Fixed then
         Load_Constant (R, Unsigned_64 (Word_Of (E.V.P)));
      else
         Put (Truncate, R, Reg (In_Register (E)), True);
         Put_8 (16#83#, 7, Reg (R), 1, True);      --  only the least integer, the answer for
         Leave_If (Overflowed);                    --  what does not fit, overflows less 1
      end if;
   end Word_From;

   procedure Bitwise (O : Op) is
      B : constant Item := Peek (0);
      A : constant Item := Peek (1);
      Z : Pool;
   begin
      Need (A, Number_Value);
      Need (B, Number_Value);
      Word_From (RDX, A);
      Word_From (RCX, B);
      case O is
         when Bit_And => Put (16#23#, RDX, Reg (RCX));
         when Bit_Or  => Put (16#0B#, RDX, Reg (RCX));
         when Bit_Xor => Put (16#33#, RDX, Reg (RCX));
         when Shl     => Put (16#D3#, 4, Reg (RDX));         --  by CL, modulo 32
         when Sar     => Put (16#D3#, 7, Reg (RDX));
         when others  => Put (16#D3#, 5, Reg (RDX));
      end case;
      Z := New_Xmm;
      if O = Shr then
         Move (RDX, Reg (RDX), False);             --  a shift by 0 need not clear the high half
         Convert (Z, RDX);
      else
         Convert (Z, RDX, False);
      end if;
      Drop (2);
      Push_Xmm (Z);
   end Bitwise;

   --  A register with E + By.
   function Moved_By (E : Item; By : Unsigned_64) return Pool is
      X   : constant Pool := In_Register (E);
      One : constant Pool := In_Register ((Place => Fixed, Number => True, V => Number (By), others => <>));
      Z   : constant Pool := New_Xmm;
   begin
      Put (Copy_Double, Z, Reg (X));
      Put (Add_Double, Z, Reg (One));
      return Z;
   end Moved_By;
   Plus_One  : constant Unsigned_64 := To_Bits (1.0);
   Minus_One : constant Unsigned_64 := To_Bits (-1.0);

   ------------------------------------------------------------------------
   --  Locals and contexts
   ------------------------------------------------------------------------

   function Local_Item (R : Natural) return Item is
     ((Place => In_Local, Number => Known_Kind (R) = K_Pos (Number_Value), R => R, others => <>));

   --  Local R := E, which is popped or is not on the stack.
   procedure Set_Local (R : Natural; E : Item) is
      Was_Number : constant Boolean := Known_Kind (R) = K_Pos (Number_Value);
   begin
      if E.Place = In_Local and then E.R = R then
         return;
      end if;
      --  Entries that are this local's old value.
      for K in 1 .. Count loop
         if Items (K).Place = In_Local and then Items (K).R = R then
            Save (Items (K));
            Items (K).Place := In_Home;
         end if;
      end loop;
      Store_Value (Local (R), E, Kind_Too => not (Was_Number and then E.Number));
      for X in Pool loop
         if Local_Of (X) = R then
            Local_Of (X) := Unknown;
         end if;
      end loop;
      if E.Place = In_Xmm then
         Local_Of (E.R) := (if R <= Max_Known then R else Unknown);
      end if;
      if R <= Max_Known then
         Known (R) := (if E.Number then K_Pos (Number_Value)
                       elsif E.Place = Fixed then K_Pos (E.V.Kind)
                       elsif E.Place = In_Local then Known_Kind (E.R)
                       else Unknown);
      end if;
   end Set_Local;

   --  RSI: the number of the slot B of the context A up. Uses RAX.
   procedure Find_Slot (A, B : Natural) is
   begin
      Move (RAX, Reg (R14), False);
      for K in 1 .. A loop
         Times (RAX, Context_Size);
         Move (RAX, Mem (R11, RAX, A_Context.Parent'Position), False);
      end loop;
      Times (RAX, Context_Size);
      Move (RSI, Mem (R11, RAX, A_Context.Slots'Position), False);
      if B /= 0 then
         Put_32 (16#81#, 0, Reg (RSI), B);
      end if;
   end Find_Slot;

   ------------------------------------------------------------------------
   --  Properties
   ------------------------------------------------------------------------

   procedure Push_Length (R : Register; Popped : Natural) is
      Z : constant Pool := New_Xmm;
   begin
      Convert (Z, R);
      Drop (Popped);
      Push_Xmm (Z);
   end Push_Length;

   procedure Get_Property (I : Instruction) is
      E      : constant Item := Peek;
      Cc     : Cache renames Caches (I.C);
      Popped : constant Natural := (if I.Code = Get_Named then 1 else 0);
      Not_Array, Done : Label;
      procedure Need_Epoch is
      begin
         Load_Constant (RDX, To_Word (H.Proto_Epoch'Address));
         Move (RDX, Mem (RDX));
         Compare (RDX, Cache_At (I.C) + Cc.Epoch'Position, True);
         Leave_If (Not_Equal);
      end Need_Epoch;
      --  RAX: the number of the slot the cache gives in its holder.
      procedure In_Holder is
      begin
         Move (RAX, Cache_At (I.C) + Cc.Holder'Position, False);
         Times (RAX, Object_Size);
         Move (RAX, Mem (R15, RAX, An_Object.Slots'Position), False);
         Plus (RAX, Cache_At (I.C) + Cc.Slot'Position);
      end In_Holder;
   begin
      if I.A = A_Length and then Cc.Shape = 0 then
         Not_Array := New_Label;
         Done := New_Label;
         Load_Kind (RAX, E);
         Load_Payload (RCX, E);
         Compare_Constant (RAX, K_Pos (Object_Value));
         Jump_If (Not_Equal, Not_Array);
         Times (RCX, Object_Size);
         Plus (RCX, Reg (R15), True);
         Compare_Byte (Mem (RCX, An_Object.Class'Position), Object_Class'Pos (Array_Object));
         Leave_If (Not_Equal);
         Move (RAX, Mem (RCX, An_Object.Length'Position), False);
         Jump (Done);
         Bind (Not_Array);
         Compare_Constant (RAX, K_Pos (String_Value));
         Leave_If (Not_Equal);
         Times (RCX, String_Size);
         Load_Constant (RDX, Zeroth (H.Strings'Address, String_Size));
         Move (RAX, Mem (RDX, RCX, A_String.Length'Position), False);
         Bind (Done);
         Push_Length (RAX, Popped);
         return;
      end if;
      if Cc.Place = In_String_Proto and then Cc.Holder /= 0 then
         Need (E, String_Value);
         Compare_Byte (Cache_At (I.C) + Cc.Place'Position, Cache_Place'Pos (In_String_Proto));
         Leave_If (Not_Equal);
         Need_Epoch;
         In_Holder;
         Push_Slot (RAX, Popped);
         return;
      end if;
      Need_Object (RSI, E);
      Move (RAX, Cache_At (I.C) + Cc.Shape'Position, False);
      Compare (RAX, Mem (RSI, An_Object.Shape'Position));
      Leave_If (Not_Equal);
      Compare_Byte (Cache_At (I.C) + Cc.Place'Position, Cache_Place'Pos (Cc.Place));
      Leave_If (Not_Equal);
      case Cc.Place is
         when In_Own | In_String_Proto =>
            Move (RAX, Mem (RSI, An_Object.Slots'Position), False);
            Plus (RAX, Cache_At (I.C) + Cc.Slot'Position);
         when In_Proto =>
            Need_Epoch;
            In_Holder;
         when In_Binding =>
            Load_Payload (RCX, E);
            Compare (RCX, Cache_At (I.C) + Cc.Holder'Position);
            Leave_If (Not_Equal);
            Move (RAX, Cache_At (I.C) + Cc.Slot'Position, False);
      end case;
      Push_Slot (RAX, Popped);
   end Get_Property;

   --  The object at RSI gets the property its cache C adds, with E; leaves
   --  when the cache does not say, or it has no room. Uses RAX, RCX, RDX.
   procedure Add_Property (C : Natural; E : Item) is
      Cc : Cache renames A_Cache;
   begin
      Move (RCX, Cache_At (C) + Cc.Next'Position, False);
      Move (RAX, Reg (RCX), False);
      Times (RAX, Shape_Size);
      Load_Constant (RDX, Zeroth (H.Shapes'Address, Shape_Size));
      Move (RAX, Mem (RDX, RAX, A_Shape.Slot'Position), False);
      Compare (RAX, Mem (RSI, An_Object.Capacity'Position));
      Leave_If (Above_Equal);
      Plus (RAX, Mem (RSI, An_Object.Slots'Position));
      Shift_Left_By (RAX, 4);
      Store_Value (Mem (RBX, RAX, 0), E);
      Store (Mem (RSI, An_Object.Shape'Position), RCX, False);
   end Add_Property;

   procedure Set_Property (I : Instruction) is
      V : constant Item := Peek (0);
      T : constant Item := Peek (1);
      Cc     : Cache renames A_Cache;
      Adds   : constant Label := New_Label;
      Done   : constant Label := New_Label;
   begin
      Need_Object (RSI, T);
      Move (RAX, Mem (RSI, An_Object.Shape'Position), False);
      Compare (RAX, Cache_At (I.C) + Cc.Shape'Position);
      Jump_If (Not_Equal, Adds);
      Move (RAX, Mem (RSI, An_Object.Slots'Position), False);
      Plus (RAX, Cache_At (I.C) + Cc.Slot'Position);
      Shift_Left_By (RAX, 4);
      Compare_Byte (Mem (RBX, RAX, 0), K_Pos (Empty));
      Leave_If (Equal);
      Store_Value (Mem (RBX, RAX, 0), V);
      Jump (Done);
      Bind (Adds);
      Compare (RAX, Cache_At (I.C) + Cc.Add_Shape'Position);
      Leave_If (Not_Equal);
      Load_Constant (RDX, To_Word (H.Proto_Epoch'Address));
      Move (RDX, Mem (RDX));
      Compare (RDX, Cache_At (I.C) + Cc.Epoch'Position, True);
      Leave_If (Not_Equal);
      Compare_Byte (Mem (RSI, An_Object.Class'Position), Object_Class'Pos (Ordinary));
      Leave_If (Not_Equal);
      Compare_Byte (Mem (RSI, An_Object.Extensible'Position), 0);
      Leave_If (Equal);
      Put_32 (16#81#, 7, Mem (RSI, An_Object.Root'Position), 0);
      Leave_If (Not_Equal);
      Add_Property (I.C, V);
      Bind (Done);
      Drop (2);
      Push_Again (V);
   end Set_Property;

   procedure Define_Property (I : Instruction) is
      V : constant Item := Peek (0);
      T : constant Item := Peek (1);
   begin
      Need_Object (RSI, T);
      Move (RAX, Mem (RSI, An_Object.Shape'Position), False);
      Compare (RAX, Cache_At (I.C) + A_Cache.Add_Shape'Position);
      Leave_If (Not_Equal);
      Put_32 (16#81#, 7, Mem (RSI, An_Object.Root'Position), 0);
      Leave_If (Not_Equal);
      Add_Property (I.C, V);
      Drop (1);
   end Define_Property;

   procedure Get_Element is
      K : constant Item := Peek (0);
      V : constant Item := Peek (1);
      X : Pool;
      Not_Object : constant Label := New_Label;
      Found      : constant Label := New_Label;
   begin
      Need (K, Number_Value);
      X := In_Register (K);
      Whole (RAX, X);
      Load_Kind (RCX, V);
      Load_Payload (RSI, V);
      Compare_Constant (RCX, K_Pos (Object_Value));
      Jump_If (Not_Equal, Not_Object);
      Times (RSI, Object_Size);
      Plus (RSI, Reg (R15), True);
      Compare_Byte (Mem (RSI, An_Object.Class'Position), Object_Class'Pos (Array_Object));
      Leave_If (Not_Equal);
      Move (RCX, Mem (RSI, An_Object.Length'Position), False);
      Compare (RAX, Reg (RCX), True);              --  a negative index is a large one
      Leave_If (Above_Equal);
      Plus (RAX, Mem (RSI, An_Object.Elements'Position));
      Shift_Left_By (RAX, 4);
      Load_Byte (RCX, Mem (RBX, RAX, 0));
      Compare_Constant (RCX, K_Pos (Empty));
      Leave_If (Equal);
      Move (RDX, Mem (RBX, RAX, Payload));
      Jump (Found);
      --  One unit of a string: a string made already (the units under 256).
      Bind (Not_Object);
      Compare_Constant (RCX, K_Pos (String_Value));
      Leave_If (Not_Equal);
      Times (RSI, String_Size);
      Load_Constant (RDX, Zeroth (H.Strings'Address, String_Size));
      Plus (RSI, Reg (RDX), True);
      Move (RCX, Mem (RSI, A_String.Length'Position), False);
      Compare (RAX, Reg (RCX), True);
      Leave_If (Above_Equal);
      Plus (RAX, Mem (RSI, A_String.First'Position));
      Plus (RAX, Reg (RAX), True);
      Load_Constant (RDX, Zeroth (H.Units'Address, 2));
      Put (16#0FB7#, RAX, Mem (RDX, RAX, 0));
      Compare_Constant (RAX, 255);
      Leave_If (Above);
      Shift_Left_By (RAX, 2);
      Load_Constant (RDX, To_Word (Unit_Strings'Address));
      Move (RDX, Mem (RDX, RAX, 0), False);
      Test (RDX);
      Leave_If (Equal);
      Load_Constant (RCX, Unsigned_64 (K_Pos (String_Value)));
      Bind (Found);
      Drop (2);
      Put (16#88#, RCX, Home (Depth + 1));
      Store (Home (Depth + 1) + Payload, RDX);
      Push_Home;
   end Get_Element;

   procedure Set_Element_Of is
      E : constant Item := Peek (0);
      K : constant Item := Peek (1);
      V : constant Item := Peek (2);
   begin
      Need (K, Number_Value);
      Whole (RAX, In_Register (K));
      Need_Object (RSI, V);
      Compare_Byte (Mem (RSI, An_Object.Class'Position), Object_Class'Pos (Array_Object));
      Leave_If (Not_Equal);
      Compare_Byte (Mem (RSI, An_Object.Extensible'Position), 0);
      Leave_If (Equal);
      Compare_Byte (Mem (RSI, An_Object.Index_Props'Position), 0);
      Leave_If (Not_Equal);
      Move (RCX, Mem (RSI, An_Object.Length'Position), False);
      Compare (RAX, Reg (RCX), True);
      Leave_If (Above_Equal);
      Plus (RAX, Mem (RSI, An_Object.Elements'Position));
      Shift_Left_By (RAX, 4);
      Store_Value (Mem (RBX, RAX, 0), E);
      Drop (3);
      Push_Again (E);
   end Set_Element_Of;

   procedure Get_Global (I : Instruction) is
      G : constant Operand := Mem (R15, Global * Object_Size);
   begin
      Move (RAX, Cache_At (I.C) + A_Cache.Shape'Position, False);
      Test (RAX);
      Leave_If (Equal);
      Compare (RAX, G + An_Object.Shape'Position);
      Leave_If (Not_Equal);
      Move (RAX, G + An_Object.Slots'Position, False);
      Plus (RAX, Cache_At (I.C) + A_Cache.Slot'Position);
      Push_Slot (RAX, 0);
   end Get_Global;

   ------------------------------------------------------------------------
   --  Calls
   ------------------------------------------------------------------------

   --  A call comes to a function's prologue with RSI: the callee's object,
   --  RDX: the address of the callee in Stack, ECX: the arguments' number,
   --  EAX: the instruction to come back to.
   procedure Call_Function (Argc : Natural) is
   begin
      Save_All;
      Need (Peek (Argc + 1), Object_Value);
      Load_Payload (RSI, Peek (Argc + 1));
      Times (RSI, Object_Size);
      Plus (RSI, Reg (R15), True);
      Compare_Byte (Mem (RSI, An_Object.Class'Position), Object_Class'Pos (Script_Function));
      Leave_If (Not_Equal);
      Compare_Byte (Mem (RSI, An_Object.Is_Class'Position), 0);
      Leave_If (Not_Equal);
      Move (RAX, Mem (RSI, An_Object.Code'Position), False);
      Times (RAX, Heat'Component_Size / 8);
      Load_Constant (RDX, To_Word (Heat'Address));
      Move (R8, Mem (RDX, RAX, Heat (0).Entry_Point'Position));
      Test (R8, True);
      Leave_If (Equal);
      Address_Of (RDX, Home (Depth - Argc - 1));
      Load_Constant (RCX, Unsigned_64 (Argc));
      Load_Constant (RAX, Unsigned_64 (At_PC + 1));
      Put (16#FF#, 4, Reg (R8));
   end Call_Function;

   procedure Prologue (F : Natural; Info : Function_Info) is
      Fail      : constant Label := New_Label;
      Filled    : constant Label := New_Label;
      This_Done : Label;
      Zero      : constant Item := (Place => Fixed, V => Undefined_Value, others => <>);
   begin
      Compare (RBP, Mem (R10, S_Last_Frame), True);
      Jump_If (Above_Equal, Fail);
      Address_Of (R8, Mem (RDX, (2 + Info.Registers + 64) * Value_Size));
      Compare (R8, Mem (R10, S_Last_Top), True);
      Jump_If (Above, Fail);
      if not Info.Is_Strict and then not Info.Is_Arrow then
         --  A primitive this is made an object by the interpreter.
         declare
            Good : constant Label := New_Label;
         begin
            Load_Byte (R8, Mem (RDX, Value_Size));
            Compare_Constant (R8, K_Pos (Object_Value));
            Jump_If (Equal, Good);
            Compare_Constant (R8, K_Pos (Null_Kind));
            Jump_If (Below_Equal, Good);
            Compare_Constant (R8, K_Pos (Empty));
            Jump_If (Not_Equal, Fail);
            Bind (Good);
         end;
      end if;
      if Info.Ctx_Slots > 0 then
         if Info.Ctx_Slots > Slot_Margin then
            Jump (Fail);
         end if;
         Move (R8, Near (H.Ctx_Run.Last'Address), False);
         Compare (R8, Near (H.Ctx_Run.Stop'Address));
         Jump_If (Above_Equal, Fail);
         --  Past the limit the interpreter has to collect.
         Move (R8, Near (H.Slot_Count'Address), False);
         Compare (R8, Near (H.Slot_Limit'Address));
         Jump_If (Above_Equal, Fail);
      end if;

      Add_Constant (RBP, Frame_Size);
      Store_Word (Mem (RBP, A_Frame.Func'Position), F);
      Store (Mem (RBP, A_Frame.Ret_PC'Position), RAX, False);
      Move (RAX, Reg (RDX));
      Put (16#2B#, RAX, Reg (R9), True);
      Shift_Right_By (RAX, 4);
      Store (Mem (RBP, A_Frame.Result_At'Position), RAX, False);
      Put_8 (16#83#, 0, Reg (RAX), 2);
      Store (Mem (RBP, A_Frame.Base'Position), RAX, False);
      Move (RAX, Mem (RDX, Payload));
      Store (Mem (RBP, A_Frame.Callee'Position), RAX, False);
      if Info.Is_Arrow then
         Load_Byte (RAX, Mem (RSI, An_Object.This_Value'Position));
         Put (16#88#, RAX, Mem (RBP, A_Frame.This'Position));
         Move (RAX, Mem (RSI, An_Object.This_Value'Position + Payload));
         Store (Mem (RBP, A_Frame.This'Position + Payload), RAX);
      else
         Load_Byte (RAX, Mem (RDX, Value_Size));
         if not Info.Is_Strict then
            --  null, undefined and nothing become the global object.
            This_Done := New_Label;
            declare
               Is_Global, Is_Given : Label;
            begin
               Is_Global := New_Label;
               Is_Given := New_Label;
               Compare_Constant (RAX, K_Pos (Null_Kind));
               Jump_If (Below_Equal, Is_Global);
               Compare_Constant (RAX, K_Pos (Empty));
               Jump_If (Not_Equal, Is_Given);
               Bind (Is_Global);
               Store_Value (Mem (RBP, A_Frame.This'Position), (Place => Fixed, V => Obj (Global), others => <>));
               Jump (This_Done);
               Bind (Is_Given);
            end;
         end if;
         Put (16#88#, RAX, Mem (RBP, A_Frame.This'Position));
         Move (RAX, Mem (RDX, Value_Size + Payload));
         Store (Mem (RBP, A_Frame.This'Position + Payload), RAX);
         if not Info.Is_Strict then
            Bind (This_Done);
         end if;
      end if;
      Store (Mem (RBP, A_Frame.Caller_Ctx'Position), R14, False);
      Store_Word (Mem (RBP, A_Frame.Args'Position), 0);
      Store_Value (Mem (RBP, A_Frame.New_Target'Position), Zero);
      Store_Byte (Mem (RBP, A_Frame.Construct'Position), 0);
      Store_Word (Mem (RBP, A_Frame.Gen'Position), 0);

      --  The registers: the arguments not given, then the other locals.
      Address_Of (R12, Mem (RDX, 2 * Value_Size));
      for K in 0 .. Integer'Min (Info.Params, Info.Registers) - 1 loop
         declare
            Given : constant Label := (if K = 0 then Filled else New_Label);
         begin
            if K = 0 then
               Compare_Constant (RCX, Info.Params);
               Jump_If (Above_Equal, Filled);
               declare
                  Has_First : constant Label := New_Label;
               begin
                  Compare_Constant (RCX, 0);
                  Jump_If (Above, Has_First);
                  Store_Value (Local (0), Zero);
                  Bind (Has_First);
               end;
            else
               Compare_Constant (RCX, K);
               Jump_If (Above, Given);
               Store_Value (Local (K), Zero);
               Bind (Given);
            end if;
         end;
      end loop;
      Bind (Filled);
      for K in Info.Params .. Info.Registers - 1 loop
         Store_Value (Local (K), Zero);
      end loop;
      Address_Of (R13, Mem (R12, (Info.Registers - 1) * Value_Size));

      Move (R14, Mem (RSI, An_Object.Context'Position), False);
      if Info.Ctx_Slots > 0 then
         --  A new context under it: RAX its number, RCX its first slot.
         Move (RAX, Near (H.Ctx_Run.Last'Address), False);
         Put_8 (16#83#, 0, Reg (RAX), 1);
         Store (Near (H.Ctx_Run.Last'Address), RAX, False);
         Move (RCX, Near (H.Slot_Count'Address), False);
         Put_8 (16#83#, 0, Reg (RCX), 1);
         Put_32 (16#81#, 0, Near (H.Slot_Count'Address), Info.Ctx_Slots);
         Move (RDX, Reg (RAX), False);
         Times (RDX, Context_Size);
         Plus (RDX, Reg (R11), True);
         Store (Mem (RDX, A_Context.Parent'Position), R14, False);
         Store (Mem (RDX, A_Context.Slots'Position), RCX, False);
         Store_Word (Mem (RDX, A_Context.Count'Position), Info.Ctx_Slots);
         Move (R14, Reg (RAX), False);
         Shift_Left_By (RCX, 4);
         for K in 0 .. Info.Ctx_Slots - 1 loop
            Store_Value (Mem (RBX, RCX, K * Value_Size), Zero);
         end loop;
      end if;
      Jump (Spot_Of (Info.First));

      --  No room: back to the call, for the interpreter to do or refuse.
      Bind (Fail);
      Shift_Left_By (RCX, 4);
      Address_Of (R13, Mem (RDX, RCX, Value_Size));
      Put_8 (16#83#, 5, Reg (RAX), 1);
      Jump (1);
   end Prologue;

   procedure Return_Value is
      E : constant Item := Peek;
   begin
      Compare_Byte (Mem (RBP, A_Frame.Construct'Position), 0);
      Leave_If (Not_Equal);
      Compare (RBP, Mem (R10, S_Entry_Frame), True);
      Leave_If (Below_Equal);
      Move (RCX, Mem (RBP, A_Frame.Result_At'Position), False);
      Shift_Left_By (RCX, 4);
      Plus (RCX, Reg (R9), True);
      Store_Value (Mem (RCX), E);
      Move (R13, Reg (RCX));
      Move (R14, Mem (RBP, A_Frame.Caller_Ctx'Position), False);
      Move (RAX, Mem (RBP, A_Frame.Ret_PC'Position), False);
      Add_Constant (RBP, -Frame_Size);
      Move (R12, Mem (RBP, A_Frame.Base'Position), False);
      Shift_Left_By (R12, 4);
      Plus (R12, Reg (R9), True);
      --  The caller's code from there, when it has some.
      Load_Constant (RDX, Zeroth (Native'Address, 4));
      Move (RCX, Reg (RAX), False);
      Shift_Left_By (RCX, 2);
      Move (RCX, Mem (RDX, RCX, 0), False);
      Test (RCX);
      Jump_If (Equal, 1);
      Load_Constant (RDX, To_Word (Region));
      Plus (RCX, Reg (RDX), True);
      Put (16#FF#, 4, Reg (RCX));
   end Return_Value;

   ------------------------------------------------------------------------
   --  Instructions
   ------------------------------------------------------------------------

   --  Instructions with no quick way here.
   function Is_Foreign_Op (PC : Natural) return Boolean is
     (Pg.Code (PC).Code not in
        Nop | Pop | Dup | Dup2 | Swap | Rot3 | Push_Undefined | Push_Null | Push_True | Push_False | Push_Empty
        | Push_Number | Push_String | Load_Local | Store_Local | Put_Local | Check_Local | Load_Ctx | Store_Ctx
        | Check_Ctx | Load_Global | Pop_Context | Load_This | Get_Named | Get_Named_Keep | Set_Named | Get_Keyed
        | Set_Keyed | Define_Named | Add | Sub | Mul | Div | Modulo | Shl | Sar | Shr | Bit_And | Bit_Or | Bit_Xor
        | Eq | Ne | Strict_Eq | Strict_Ne | Lt | Gt | Le | Ge | Neg | Op_Not | To_Numeric | Inc | Dec
        | Interpres.Bytecode.Jump | Jump_If_False | Jump_If_True | Jump_If_False_Keep | Jump_If_True_Keep
        | Jump_If_Not_Nullish_Keep | Jump_If_Nullish | Jump_If_Not_Empty | Call | Return_Op
        | Load_Two_Locals | Put_Load_Local | Clear_Local | Load_Local_Number | Inc_Local | Load_Checked_Ctx
      or else (Pg.Code (PC).Code = Define_Named and then Pg.Code (PC).C = 0));

   --  Instructions the code always leaves at. Exits of a call or a return
   --  say nothing of it: it is another function that was not compiled.
   function Is_Foreign (PC : Natural) return Boolean is
     (Is_Foreign_Op (PC) or else (Exits (PC) >= Give_Up_At and then Pg.Code (PC).Code not in Call | Return_Op));

   --  How many instructions one of these stands for.
   function Width (Code : Op) return Positive is
     (case Code is
         when Load_Two_Locals | Put_Load_Local | Clear_Local | Load_Local_Number | Load_Checked_Ctx => 2,
         when Inc_Local => 3,
         when others => 1);

   --  The code of the instruction at At_PC. Next: the one after it. Ends:
   --  nothing falls through to it.
   procedure Translate (Next : in out Natural; Ends : out Boolean) is
      I : Instruction renames Pg.Code (At_PC);
   begin
      Ends := False;
      case I.Code is
         when Nop =>
            null;
         when Interpres.Bytecode.Pop =>
            Drop;
         when Dup =>
            Push_Again (Peek);
         when Dup2 =>
            declare
               A : constant Item := Peek (1);
               B : constant Item := Peek (0);
            begin
               Push_Again (A);
               Push_Again (B);
            end;
         when Swap | Rot3 =>
            declare
               N : constant Positive := (if I.Code = Swap then 2 else 3);
               T : constant Integer := Depth;
            begin
               Save_All;
               Load_Byte (RAX, Home (T));
               Move (RCX, Home (T) + Payload);
               for K in 1 .. N - 1 loop
                  Load_Byte (RDX, Home (T - K));
                  Move (RSI, Home (T - K) + Payload);
                  Put (16#88#, RDX, Home (T - K + 1));
                  Store (Home (T - K + 1) + Payload, RSI);
               end loop;
               Put (16#88#, RAX, Home (T - N + 1));
               Store (Home (T - N + 1) + Payload, RCX);
               Drop (N);
               for K in 1 .. N loop
                  Push_Home;
               end loop;
            end;
         when Push_Undefined =>
            Push_Fixed (Undefined_Value);
         when Push_Null =>
            Push_Fixed (Null_Value);
         when Push_True =>
            Push_Fixed (True_Value);
         when Push_False =>
            Push_Fixed (False_Value);
         when Push_Empty =>
            Push_Fixed (Empty_Value);
         when Push_Number =>
            Push_Fixed (Number (Pg.Consts (I.A)));
         when Push_String =>
            Push_Fixed (Str (I.A));
         when Load_Local =>
            Push (Local_Item (I.A));
         when Store_Local =>
            declare
               E : constant Item := Peek;
            begin
               Set_Local (I.A, E);
            end;
         when Put_Local =>
            declare
               E : constant Item := Pop;
            begin
               Set_Local (I.A, E);
            end;
         when Check_Local | Check_Ctx =>
            declare
               E : constant Item := Peek;
            begin
               if E.Place = Fixed and then E.V.Kind = Empty then
                  Jump (Way_Out);
               elsif not E.Number and then E.Place in In_Home | In_Local
                 and then not (E.Place = In_Local and then Known_Kind (E.R) not in Unknown | K_Pos (Empty))
               then
                  Compare_Byte (Place_Of (E), K_Pos (Empty));
                  Leave_If (Equal);
               end if;
            end;
         when Load_Ctx =>
            Find_Slot (I.A, I.B);
            Shift_Left_By (RSI, 4);
            Load_Byte (RCX, Mem (RBX, RSI, 0));
            Move (RDX, Mem (RBX, RSI, Payload));
            Put (16#88#, RCX, Home (Depth + 1));
            Store (Home (Depth + 1) + Payload, RDX);
            Push_Home;
         when Load_Checked_Ctx =>
            Find_Slot (I.A, I.B);
            Push_Slot (RSI, 0);
         when Store_Ctx =>
            Find_Slot (I.A, I.B);
            Shift_Left_By (RSI, 4);
            Store_Value (Mem (RBX, RSI, 0), Peek);
         when Load_Global =>
            Get_Global (I);
         when Pop_Context =>
            Move (RAX, Reg (R14), False);
            Times (RAX, Context_Size);
            Move (R14, Mem (R11, RAX, A_Context.Parent'Position), False);
         when Load_This =>
            Load_Byte (RCX, Mem (RBP, A_Frame.This'Position));
            Compare_Constant (RCX, K_Pos (Empty));
            Leave_If (Equal);
            Move (RDX, Mem (RBP, A_Frame.This'Position + Payload));
            Put (16#88#, RCX, Home (Depth + 1));
            Store (Home (Depth + 1) + Payload, RDX);
            Push_Home;
         when Get_Named | Get_Named_Keep =>
            Get_Property (I);
         when Set_Named =>
            Set_Property (I);
         when Define_Named =>
            Define_Property (I);
         when Get_Keyed =>
            Get_Element;
         when Set_Keyed =>
            Set_Element_Of;
         when Add | Sub | Mul | Div =>
            Arithmetic (I.Code);
         when Modulo =>
            Remainder;
         when Shl | Sar | Shr | Bit_And | Bit_Or | Bit_Xor =>
            Bitwise (I.Code);
         when Eq | Ne | Strict_Eq | Strict_Ne | Lt | Gt | Le | Ge =>
            Comparison (I.Code, Next);
         when Neg =>
            declare
               E : constant Item := Peek;
               Z : Pool;
            begin
               Need (E, Number_Value);
               Load_Payload (RAX, E);
               Put_8 (16#0FBA#, 7, Reg (RAX), 63, True);       --  BTC: the other sign
               Z := New_Xmm;
               Put (From_Bits, Z, Reg (RAX), True);
               Drop;
               Push_Xmm (Z);
            end;
         when Op_Not =>
            --  Find_Reader counts the Nots that follow; this one turns it once.
            declare
               E  : constant Item := Pop;
               Rd : Reader;
            begin
               Next := At_PC;
               if Target (At_PC - First_PC) then
                  Target (At_PC - First_PC) := False;
                  Find_Reader (Next, Rd);
                  Target (At_PC - First_PC) := True;
               else
                  Find_Reader (Next, Rd);
               end if;
               Truth_Of (E, Rd.If_True, Rd.If_False);
               Answer (Rd);
            end;
         when To_Numeric =>
            Need (Peek, Number_Value);
            if Count > 0 then
               Items (Count).Number := True;
            end if;
         when Inc | Dec =>
            Need (Peek, Number_Value);
            declare
               Z : constant Pool := Moved_By (Peek, (if I.Code = Inc then Plus_One else Minus_One));
            begin
               Drop;
               Push_Xmm (Z);
            end;
         when Interpres.Bytecode.Jump =>
            Settle;
            X86.Jump (Spot_Of (I.A));
            Ends := True;
         when Jump_If_False | Jump_If_True =>
            declare
               E  : constant Item := Pop;
               Rd : Reader;
            begin
               --  Found as its own reader.
               Next := At_PC;
               if Target (At_PC - First_PC) then
                  Target (At_PC - First_PC) := False;
                  Find_Reader (Next, Rd);
                  Target (At_PC - First_PC) := True;
               else
                  Find_Reader (Next, Rd);
               end if;
               Truth_Of (E, Rd.If_True, Rd.If_False);
               Answer (Rd);
            end;
         when Jump_If_False_Keep | Jump_If_True_Keep =>
            declare
               Goes, Stays : Label;
            begin
               Settle;
               Goes := Spot_Of (I.A);
               Stays := New_Label;
               if I.Code = Jump_If_False_Keep then
                  Truth_Of (Peek, Stays, Goes);
               else
                  Truth_Of (Peek, Goes, Stays);
                  X86.Jump (Goes);
               end if;
               Bind (Stays);
               Drop;
            end;
         when Jump_If_Not_Nullish_Keep =>
            declare
               Stays : constant Label := New_Label;
            begin
               Settle;
               Nullish_Of (Peek, Stays, Spot_Of (I.A));
               Bind (Stays);
               Drop;
            end;
         when Jump_If_Nullish =>
            declare
               Stays : constant Label := New_Label;
               Goes  : constant Label := New_Label;
            begin
               Settle;
               Nullish_Of (Peek, Goes, Stays);
               Bind (Goes);
               Address_Of (R13, Mem (R13, -(I.C * Value_Size)));
               Store_Value (Mem (R13), (Place => Fixed, V => Undefined_Value, others => <>));
               X86.Jump (Spot_Of (I.A));
               Bind (Stays);
            end;
         when Jump_If_Not_Empty =>
            declare
               Stays : constant Label := New_Label;
            begin
               Settle;
               Load_Kind (RAX, Peek);
               Compare_Constant (RAX, K_Pos (Undefined));
               Jump_If (Equal, Stays);
               Compare_Constant (RAX, K_Pos (Empty));
               Jump_If (Not_Equal, Spot_Of (I.A));
               Bind (Stays);
               Drop;
            end;
         when Call =>
            Call_Function (I.A);
            Ends := True;
         when Return_Op =>
            Return_Value;
            Ends := True;
         when Load_Two_Locals =>
            Push (Local_Item (I.A));
            Push (Local_Item (Pg.Code (At_PC + 1).A));
         when Put_Load_Local =>
            declare
               E : constant Item := Pop;
            begin
               Set_Local (I.A, E);
               Push (Local_Item (Pg.Code (At_PC + 1).A));
            end;
         when Clear_Local =>
            Set_Local (I.A, (Place => Fixed, V => Empty_Value, others => <>));
         when Load_Local_Number =>
            Push (Local_Item (I.A));
            Push_Fixed (Number (Pg.Consts (Pg.Code (At_PC + 1).A)));
         when Inc_Local =>
            declare
               E : Item := Local_Item (I.A);
            begin
               Need (E, Number_Value);
               E.Number := True;
               Set_Local (I.A, (Place => In_Xmm, Number => True, R => Moved_By (E, Plus_One), others => <>));
            end;
         when others =>
            raise Abandon;
      end case;
   end Translate;

   ------------------------------------------------------------------------
   --  A function
   ------------------------------------------------------------------------

   procedure Mark (PC : Integer) is
   begin
      if PC in First_PC .. Last_PC then
         Target (PC - First_PC) := True;
      end if;
   end Mark;

   --  All of it; leaves the code in the buffer.
   procedure Write_Function (F : Natural; Info : Function_Info; Call_Label : out Label) is
      Next : Natural;
      Ends : Boolean := True;
      Leave_Label : constant Label := New_Label;      --  label 1: the common way out
   begin
      pragma Assert (Leave_Label = 1);
      Call_Label := 0;
      Stub_Count := 0;
      Stub_Item_Count := 0;
      for K in 0 .. Last_PC - First_PC loop
         Target (K) := False;
         Spot (K) := New_Label;
      end loop;
      Mark (First_PC);
      for PC in First_PC .. Last_PC loop
         declare
            I : Instruction renames Pg.Code (PC);
         begin
            if I.Code in Interpres.Bytecode.Jump | Jump_If_False | Jump_If_True | Jump_If_False_Keep
              | Jump_If_True_Keep | Jump_If_Not_Nullish_Keep | Jump_If_Nullish | Jump_If_Not_Empty | Try_Begin
              | For_In_Next | Iter_Next
            then
               Mark (I.A);
            end if;
            if Is_Foreign (PC) or else I.Code = Call then
               Mark (PC + 1);
            end if;
         end;
      end loop;

      At_PC := First_PC;
      while At_PC <= Last_PC loop
         if Target (At_PC - First_PC) then
            if not Ends then
               Settle;
            end if;
            Forget;
            Bind (Spot (At_PC - First_PC));
         end if;
         if Ends and then not Target (At_PC - First_PC) then
            --  Nothing comes here.
            Next := At_PC + 1;
         elsif Is_Foreign (At_PC) then
            Settle;
            Leave_Now (At_PC);
            Ends := True;
            Next := At_PC + 1;
         else
            if Count > Max_Items / 2 or else (for all X in 2 .. 8 => In_Use (X)) then
               Save_All;
               Count := 0;
            end if;
            Pinned := [others => False];
            Old_Items := Items;
            Old_Count := Count;
            Old_Depth := Depth;
            Stub_Here := 0;
            Next := At_PC + Width (Pg.Code (At_PC).Code);
            Translate (Next, Ends);
            --  When code may jump among the instructions this one stands for,
            --  they are written too, and passed over from here.
            if not Ends and then (for some P in At_PC + 1 .. Integer'Min (Next - 1, Last_PC) => Target (P - First_PC))
            then
               Mark (Next);
               Settle;
               X86.Jump (Spot_Of (Next));
               Ends := True;
               Next := At_PC + 1;
            end if;
         end if;
         At_PC := Next;
      end loop;
      if not Ends then
         raise Abandon;
      end if;
      if Info.Plain_Call then
         Call_Label := New_Label;
         Forget;
         Bind (Call_Label);
         Prologue (F, Info);
      end if;
      Write_Stubs;
   end Write_Function;

   procedure Compile (F : Natural) is
      Info   : Function_Info renames Pg.Funcs (F);
      Start  : constant Natural := Used;
      Base_Of_Code : constant System.Address := To_Address (To_Word (Region) + Unsigned_64 (Start));
      Caller : Label;
      Ignored : Integer;
   begin
      Heat (F).Tries := Heat (F).Tries + 1;
      if Info.Last < Info.First or else Info.Last - Info.First >= Max_Length or else Region_Size - Used < 2**16 then
         return;
      end if;
      if C_Mprotect (Region, Region_Size, Read_Write) /= 0 then
         On := False;
         return;
      end if;
      First_PC := Info.First;
      Last_PC := Info.Last;
      begin
         Open (Base_Of_Code, Region_Size - Used);
         Forget;
         Write_Function (F, Info, Caller);
         --  The common way out is far behind: a jump to it from here.
         Bind (1);
         Byte_Out (16#E9#);
         declare
            Distance : constant Unsigned_32 := Unsigned_32 (Leave_At) - Unsigned_32 (Start + Written + 4);
         begin
            for K in 0 .. 3 loop
               Byte_Out (Unsigned_8 (Shift_Right (Distance, 8 * K) and 16#FF#));
            end loop;
         end;
         if not Overflow and then Link then
            for PC in First_PC .. Last_PC loop
               if Target (PC - First_PC) then
                  Native (PC) := Unsigned_32 (Start + Offset_Of (Spot (PC - First_PC)));
                  --  An entry that only leaves is none.
                  Pg.Code (PC).Has_Native := not Is_Foreign (PC);
               end if;
            end loop;
            if Caller /= 0 then
               Heat (F).Entry_Point := To_Word (Region) + Unsigned_64 (Start + Offset_Of (Caller));
            end if;
            Used := Start + Written + 15;
            Used := Used - Used mod 16;
         end if;
      exception
         when Abandon | Constraint_Error =>
            Heat (F).Tries := Max_Tries;      --  it stays as it was
      end;
      if C_Mprotect (Region, Region_Size, Read_Execute) /= 0 then
         raise Program_Error with "the compiled code cannot be made executable";
      end if;
   end Compile;

   procedure Warm (F : Natural) is
   begin
      Heat (F).Count := Heat (F).Count + 1;
      if Heat (F).Count = Hot then
         Compile (F);
      end if;
   end Warm;

   procedure Run (PC, Sp, Base : in out Natural; Entry_Fr : Natural) is
      Zero : constant Unsigned_64 := Zeroth (Stack'Address, Value_Size);
      function Top_Address (N : Natural) return Unsigned_64 is (Zero + Unsigned_64 (N) * Value_Size);
   begin
      State.Top := Top_Address (Sp);
      State.Registers := Top_Address (Base);
      State.Frame_At := To_Word (Frames (Fr)'Address);
      State.Context := Unsigned_64 (Ctx);
      State.Entry_Frame := To_Word (Frames (Entry_Fr)'Address);
      PC := To_Code (Region) (State'Address, To_Address (To_Word (Region) + Unsigned_64 (Native (PC))));
      Sp := Natural ((State.Top - Zero) / Value_Size);
      Base := Natural ((State.Registers - Zero) / Value_Size);
      Fr := Natural ((State.Frame_At - To_Word (Frames (0)'Address)) / Unsigned_64 (Frame_Size));
      Ctx := Natural (State.Context);

      --  Code that often leaves at one place is written again: the cache
      --  there may now say more. If it goes on, that place is foreign.
      if Heat (Frames (Fr).Func).Tries = 0 then
         Warm (Frames (Fr).Func);          --  a return to a function not compiled
      elsif Exits (PC) < Give_Up_At then
         Exits (PC) := Exits (PC) + 1;
         if Exits (PC) in Retry_At | Give_Up_At and then Pg.Code (PC).Code not in Call | Return_Op
           and then not Is_Foreign_Op (PC)
         then
            declare
               F : constant Natural := Frames (Fr).Func;
            begin
               if Heat (F).Tries < Max_Tries and then PC in Pg.Funcs (F).First .. Pg.Funcs (F).Last then
                  Compile (F);
               end if;
            end;
         end if;
      end if;
   end Run;

   --  The way in, at the region's start, and the common way out.
   procedure Write_Gate is
      Saved : constant array (1 .. 6) of Register := [RBX, RBP, R12, R13, R14, R15];
   begin
      Open (Region, 4096);
      for R of Saved loop
         if R >= 8 then
            Byte_Out (16#41#);
         end if;
         Byte_Out (Unsigned_8 (16#50# + R mod 8));
      end loop;
      Move (R10, Reg (RDI));
      Move (RAX, Reg (RSI));
      Load_Constant (RBX, Zeroth (H.Slots'Address, Value_Size));
      Load_Constant (R15, Zeroth (H.Objects'Address, Object_Size));
      Load_Constant (R11, Zeroth (H.Contexts'Address, Context_Size));
      Load_Constant (RDI, Zeroth (Caches.all'Address, Cache_Size));
      Load_Constant (R9, Zeroth (Stack'Address, Value_Size));
      Move (R13, Mem (R10, S_Top));
      Move (R12, Mem (R10, S_Registers));
      Move (RBP, Mem (R10, S_Frame_At));
      Move (R14, Mem (R10, S_Context));
      Put (16#FF#, 4, Reg (RAX));
      Leave_At := Written;
      Store (Mem (R10, S_Top), R13);
      Store (Mem (R10, S_Registers), R12);
      Store (Mem (R10, S_Frame_At), RBP);
      Store (Mem (R10, S_Context), R14);
      for R of reverse Saved loop
         if R >= 8 then
            Byte_Out (16#41#);
         end if;
         Byte_Out (Unsigned_8 (16#58# + R mod 8));
      end loop;
      Byte_Out (16#C3#);
      Used := 256;
   end Write_Gate;

   procedure Start is
      Target_Name : constant String := Standard'Target_Name;
      Failed      : constant Unsigned_64 := Unsigned_64'Last;
   begin
      On := False;
      if Isolated or else not Ada.Environment_Variables.Exists ("INTERPRES_JIT")
        or else Ada.Environment_Variables.Value ("INTERPRES_JIT") not in "1" | "stress"
        or else Target_Name'Length < 6
        or else Target_Name (Target_Name'First .. Target_Name'First + 5) /= "x86_64"
        or else Value'Size > 128 or else A_Value.P'Position /= Payload or else A_Value.Kind'Position /= 0
        or else Value_Stack'Component_Size /= 128 or else Slot_Pool'Component_Size /= 128
      then
         return;
      end if;
      if Region = Null_Address then
         Region := C_Mmap (Null_Address, Region_Size, Read_Write, Private_Anonymous, -1, 0);
         if To_Word (Region) = Failed then
            Region := Null_Address;
            return;
         end if;
      elsif C_Mprotect (Region, Region_Size, Read_Write) /= 0 then
         return;
      else
         --  A second script in one process: forget the first's code.
         Native := [others => 0];
         Exits := [others => 0];
         Heat := [others => <>];
      end if;
      Hot := (if Ada.Environment_Variables.Value ("INTERPRES_JIT") = "stress" then 1 else 400);
      Write_Gate;
      State.Last_Frame := To_Word (Frames (Max_Frames)'Address);
      State.Last_Top := Zeroth (Stack'Address, Value_Size) + Max_Stack * Value_Size;
      On := C_Mprotect (Region, Region_Size, Read_Execute) = 0;
   end Start;

end Jit;
