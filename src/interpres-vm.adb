with Ada.Unchecked_Conversion;
with Ada.Unchecked_Deallocation;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Text_IO;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Directories;
with System.Storage_Elements;
with Interfaces; use Interfaces;
with Interpres.AST; use Interpres.AST;
with Interpres.Parser;
with Interpres.Heap; use Interpres.Heap;
with Interpres.Bytecode; use Interpres.Bytecode;
with Interpres.Compiler;
with Interpres.Doubles;
with Interpres.Numbers;
with Interpres.UTF16; use Interpres.UTF16;
with Interpres.Regex;
with Interpres.Bignum;
with Interpres.Zones;

package body Interpres.VM is
   Isolated : Boolean := False;

   procedure Isolate is
   begin
      Isolated := True;
      Interpres.Zones.Stay_In_UTC;
   end Isolate;

   ------------------------------------------------------------------------
   --  State
   ------------------------------------------------------------------------

   type Store_Access is access Store;
   type Program_Access is access Interpres.Compiler.Program;
   type Tree_Access is access Tree;
   type Cache_Access is access Cache_Table;

   H  : Store_Access;
   Pg : Program_Access;
   Caches : Cache_Access;

   Max_Stack  : constant := 2**20;
   Max_Frames : constant := 9_000;
   Max_Handlers : constant := 4_096;

   type Value_Stack is array (1 .. Max_Stack) of Value;
   pragma Suppress_Initialization (Value_Stack);
   Stack : Value_Stack;

   type Frame is record
      Func       : Natural := 0;
      Ret_PC     : Natural := 0;
      Base       : Natural := 0;
      Result_At  : Natural := 0;
      Callee     : Object_Id := 0;
      This       : Value;
      Caller_Ctx : Context_Id := 0;
      Args       : Object_Id := 0;
      New_Target : Value;
      Construct  : Boolean := False;
      Gen        : Natural := 0;     --  its coroutine, for a generator or async function
   end record;
   type Frame_Array is array (0 .. Max_Frames) of Frame;
   Frames : Frame_Array;

   type Handler is record
      Fr  : Natural := 0;
      PC  : Natural := 0;
      Sp  : Natural := 0;
      Ctx : Context_Id := 0;
   end record;
   type Handler_Array is array (1 .. Max_Handlers) of Handler;
   Handlers    : Handler_Array;
   Handler_Top : Natural := 0;

   PC   : Natural := 0;
   Sp   : Natural := 0;
   Base : Natural := 0;
   Ctx  : Context_Id := 0;
   Fr   : Natural := 0;

   Native_New_Target : Value;      --  a native constructor's new.target

   --  Coroutines (their frames while suspended).
   Max_Gen_Handlers : constant := 8;
   type Saved_Handler is record
      PC     : Natural := 0;
      Rel_Sp : Integer := 0;
      Ctx    : Context_Id := 0;
   end record;
   type Saved_Handlers is array (1 .. Max_Gen_Handlers) of Saved_Handler;
   type Gen_State is (Gen_Start, Gen_Suspended, Gen_Running, Gen_Done);
   type Gen_Rec is record
      State      : Gen_State := Gen_Done;
      Func, PC   : Natural := 0;
      Ctx        : Context_Id := 0;
      Callee     : Object_Id := 0;
      This       : Value := (Undefined, 0);
      Args       : Object_Id := 0;
      New_Target : Value := (Undefined, 0);
      Saved      : Slot_Index := 0;
      Cap, Len   : Natural := 0;
      NH         : Natural := 0;
      Hs         : Saved_Handlers;
      Promise    : Object_Id := 0;   --  an async function's
      Obj        : Object_Id := 0;   --  a generator's object
   end record;
   Max_Gens : constant := 2**15;
   type Gen_Array is array (1 .. Max_Gens) of Gen_Rec;
   pragma Suppress_Initialization (Gen_Array);   --  Make_Coroutine sets each one it gives
   type Gen_List is array (1 .. Max_Gens) of Natural;
   Gens         : Gen_Array;
   Gen_Count    : Natural := 0;
   Gen_Free     : Gen_List;
   Gen_Free_Top : Natural := 0;
   Gen_Limit    : Natural := Max_Gens;     --  a collection is due past it
   Gen_Marks    : array (1 .. Max_Gens) of Boolean := [others => False];
   Suspended    : Boolean := False;   --  the frame just left was suspended, not returned from

   --  The job queue.
   type Job_Kind is (Reaction_Job, Thenable_Job, Call_Job);
   type Job is record
      Kind : Job_Kind := Call_Job;
      A, B, C : Value := (Undefined, 0);
      Flag : Boolean := False;
   end record;
   Max_Jobs : constant := 2**16;
   type Job_Array is array (1 .. Max_Jobs) of Job;
   Jobs     : Job_Array;
   Job_Head : Natural := 1;
   Job_Tail : Natural := 0;
   Max_Unhandled : constant := 4096;
   type Promise_List is array (1 .. Max_Unhandled) of Object_Id;
   Unhandled       : Promise_List;
   Unhandled_Count : Natural := 0;

   --  Timers, on a virtual clock (ms since the start).
   type Timer is record
      Id       : Natural := 0;
      Due      : Long_Float := 0.0;
      Seq      : Natural := 0;
      Fn       : Value := (Undefined, 0);
      Args     : Object_Id := 0;
      Interval : Long_Float := 0.0;
      Repeat   : Boolean := False;
      Live     : Boolean := False;
      Ref      : Boolean := True;
   end record;
   Max_Timers : constant := 4096;
   type Timer_Array is array (1 .. Max_Timers) of Timer;
   Timers      : Timer_Array;
   Timer_Count : Natural := 0;
   Timer_Seq   : Natural := 0;
   Virtual_Now : Long_Float := 0.0;
   Pending : Boolean := False;     --  an exception is being thrown
   Exc     : Value;                --  ... this one
   Caught  : Value;                --  the last one caught
   Fatal   : Boolean := False;     --  out of memory or too deep: nothing catches it
   Fatal_Status : Run_Status := Completed;

   --  Well-known objects and atoms.
   Global, Object_Proto, Function_Proto, Array_Proto, String_Proto, Number_Proto, Boolean_Proto,
   Eval_Error_Proto, URI_Error_Proto, Aggregate_Error_Proto : Object_Id := 0;
   Error_Proto, Type_Error_Proto, Range_Error_Proto, Reference_Error_Proto, Syntax_Error_Proto,
   Generator_Proto, Promise_Proto, Timeout_Proto, Date_Proto, RegExp_Proto : Object_Id := 0;
   A_Last_Index : Atom := 0;

   --  Compiled regular expressions: a RegExp object's Code is its index.
   --  A literal's compile is kept (by its source and flags atoms), so one
   --  evaluated in a loop compiles once.
   Max_Regexes : constant := 2**16;
   type Regex_Table is array (1 .. Max_Regexes) of Interpres.Regex.Pattern_Access;
   type Regex_Table_Access is access Regex_Table;
   Regexes     : constant Regex_Table_Access := new Regex_Table'(others => null);
   Regex_Count : Natural := 0;     --  the highest ever in use
   Regex_Next  : Natural := 0;     --  no free one up to here
   Regex_Used  : Natural := 0;     --  in use, or made since the last collection
   Regex_Limit : Natural := 1000;  --  a collection is due past it
   Regex_Marks : array (1 .. Max_Regexes) of Boolean := [others => False];
   type Regex_Key is record
      Src, Flags : String_Id := 0;
      Index      : Natural := 0;
   end record;
   Regex_Cache_Size : constant := 1024;
   Regex_Cache : array (0 .. Regex_Cache_Size - 1) of Regex_Key;

   procedure New_RegExp (Src, FS : String_Id; Proto : Object_Id; R : out Value; Cached : Boolean := False);
   procedure Import_Dynamic (Spec : Value; From : Natural; R : out Value);
   procedure Import_Meta_Of (M : Natural; R : out Value);
   Iterator_Proto, Symbol_Proto, Map_Proto, Set_Proto_Obj, Weak_Map_Proto, Weak_Set_Proto,
   Map_Iterator_Proto, Set_Iterator_Proto : Object_Id := 0;
   A_Length, A_Prototype, A_Constructor, A_Name, A_Message, A_To_String, A_Value_Of,
   A_Empty, A_Undefined, A_Null, A_True, A_False, A_Object, A_Function, A_Number, A_String,
   A_Boolean : Atom := 0;

   ------------------------------------------------------------------------
   --  Symbols: a table of descriptions; each has an atom (U+FFFE and its
   --  number) that is its property key.
   ------------------------------------------------------------------------

   Max_Symbols : constant := 2**16;
   type Symbol_Rec is record
      Desc       : String_Id := 0;
      Has_Desc   : Boolean := False;
      Key        : Atom := 0;
      Registered : Boolean := False;   --  Symbol.for's
   end record;
   type Symbol_Array is array (1 .. Max_Symbols) of Symbol_Rec;
   Symbols      : Symbol_Array;
   Symbol_Count : Natural := 0;

   Sym_Iterator, Sym_To_Primitive, Sym_To_String_Tag : Natural := 0;
   Sym_Match, Sym_Match_All, Sym_Replace, Sym_Search, Sym_Split : Natural := 0;
   A_Iterator, A_To_Primitive, A_To_String_Tag, A_Symbol, A_Next, A_Done, A_Value, A_Return, A_Then : Atom := 0;
   A_Bigint : Atom := 0;
   BigInt_Proto : Object_Id := 0;

   ------------------------------------------------------------------------
   --  BigInts: a table of the integers; a BigInt value's P is its number.
   ------------------------------------------------------------------------

   type Big_Access is access Interpres.Bignum.Big;
   Max_Bigs : constant := 2**22;
   --  In chunks made as they are needed: a program with few of them does
   --  not pay for clearing the whole table.
   Big_Chunk : constant := 2**10;
   type Big_Table is array (0 .. Big_Chunk - 1) of Big_Access;
   type Big_Table_Access is access Big_Table;
   Bigs      : array (0 .. Max_Bigs / Big_Chunk) of Big_Table_Access := [others => null];
   Big_Count : Natural := 0;       --  the highest ever in use
   Big_Next  : Natural := 0;       --  no free one up to here
   Big_Used  : Natural := 0;       --  in use, or made since the last collection
   Big_Limit : Natural := 2**18;   --  a collection is due past it, or past these bytes
   Big_Bytes : Long_Long_Integer := 0;
   Big_Bytes_Limit : Long_Long_Integer := 2**26;
   type Big_Mark_Array is array (1 .. Max_Bigs) of Unsigned_8;
   pragma Suppress_Initialization (Big_Mark_Array);
   Big_Marks : Big_Mark_Array;
   --  The small ones, made once: -1 .. 16.
   Small_Bigs : array (-1 .. 16) of Natural := [others => 0];

   function Big_Of (V : Value) return Interpres.Bignum.Big is
     (Bigs (Natural (V.P) / Big_Chunk) (Natural (V.P) mod Big_Chunk).all);

   procedure Out_Of_Memory;

   function Big_At (N : Natural) return Big_Access is (Bigs (N / Big_Chunk) (N mod Big_Chunk));
   function Big_Size (B : Interpres.Bignum.Big) return Long_Long_Integer is (4 * Long_Long_Integer (B.Len) + 32);

   --  The next free number, for B (0: none).
   procedure Add_Big (B : Interpres.Bignum.Big; N : out Natural) is
   begin
      N := Big_Next + 1;
      while N <= Big_Count and then Big_At (N) /= null loop
         N := N + 1;
      end loop;
      if N > Max_Bigs then
         N := 0;
         return;
      end if;
      Big_Next := N;
      if N > Big_Count then
         Big_Count := N;
         if Bigs (N / Big_Chunk) = null then
            Bigs (N / Big_Chunk) := new Big_Table'(others => null);
         end if;
      end if;
      Bigs (N / Big_Chunk) (N mod Big_Chunk) := new Interpres.Bignum.Big'(B);
      Big_Used := Big_Used + 1;
      Big_Bytes := Big_Bytes + Big_Size (B);
      if Big_Used > Big_Limit or else Big_Bytes > Big_Bytes_Limit then
         H.Due := True;
      end if;
   end Add_Big;

   function New_Big (B : Interpres.Bignum.Big) return Value is
      N : Natural;
   begin
      if B.Len <= 1 and then not (B.Neg and then B.Len = 1 and then B.M (1) /= 1)
        and then (B.Len = 0 or else B.M (1) <= 16)
      then
         declare
            I : constant Integer := (if B.Len = 0 then 0 elsif B.Neg then -1 else Integer (B.M (1)));
         begin
            if Small_Bigs (I) = 0 then
               Add_Big (B, N);
               Small_Bigs (I) := N;
            end if;
            if Small_Bigs (I) /= 0 then
               return (BigInt_Value, Unsigned_64 (Small_Bigs (I)));
            end if;
         end;
      end if;
      Add_Big (B, N);
      if N = 0 then
         Out_Of_Memory;
         return (BigInt_Value, 1);
      end if;
      return (BigInt_Value, Unsigned_64 (N));
   end New_Big;

   ------------------------------------------------------------------------
   --  Modules: each path loaded once, with its namespace.
   ------------------------------------------------------------------------

   type String_Access is access String;
   type Text_Access is access Text;
   Max_Modules : constant := 4096;
   type Module_Rec is record
      Path  : String_Access;
      NS    : Object_Id := 0;
      State : Natural := 0;          --  0 new, 1 linking or running, 2 done
      Src   : Text_Access;
   end record;
   type Module_Array is array (1 .. Max_Modules) of Module_Rec;
   Modules        : Module_Array;
   Module_Count   : Natural := 0;
   Current_Module : Natural := 0;
   Lib_Dir        : String_Access;

   ------------------------------------------------------------------------
   --  Numbers
   ------------------------------------------------------------------------

   function To_LF is new Ada.Unchecked_Conversion (Unsigned_64, Long_Float);
   function To_Bits is new Ada.Unchecked_Conversion (Long_Float, Unsigned_64);

   function Num (X : Long_Float) return Value is ((Number_Value, To_Bits (X))) with Inline;
   function LF (V : Value) return Long_Float is (To_LF (V.P)) with Inline;
   NaN_Value : constant Value := (Number_Value, Interpres.Doubles.NaN);

   function Int_Value (I : Long_Long_Integer) return Value is (Num (Long_Float (I))) with Inline;

   function Is_Callable (V : Value) return Boolean is
     (V.Kind = Object_Value and then H.Objects (Oid (V)).Class in Script_Function | Native_Function | Bound_Function);

   ------------------------------------------------------------------------
   --  Strings
   ------------------------------------------------------------------------

   function New_String (T : String) return Value is
      S : String_Id;
   begin
      Make_String (H.all, T, S);
      return Str (S);
   end New_String;

   --  The strings of one unit below 256, made once.
   Unit_Strings : array (Code_Unit range 0 .. 255) of String_Id := [others => 0];

   function Unit_String (C : Code_Unit) return String_Id is
      S : String_Id;
   begin
      if C > 255 then
         Make_String (H.all, Unit_Array'[1 => C], S);
         return S;
      end if;
      if Unit_Strings (C) = 0 then
         Make_String (H.all, Unit_Array'[1 => C], S);
         Intern (H.all, S, Unit_Strings (C));
      end if;
      return Unit_Strings (C);
   end Unit_String;

   function New_Units (U : Unit_Array) return Value is
      S : String_Id;
   begin
      if U'Length = 1 then
         return Str (Unit_String (U (U'First)));
      end if;
      Make_String (H.all, U, S);
      return Str (S);
   end New_Units;

   function Atom_Of (T : String) return Atom is
      A : Atom;
   begin
      Intern (H.all, T, A);
      return A;
   end Atom_Of;

   function Units (S : String_Id) return Unit_Array is
      L : constant Natural := Length (H.all, S);
   begin
      return R : Unit_Array (1 .. L) do
         if L > 0 then
            R := H.Units (H.Strings (S).First .. H.Strings (S).First + L - 1);
         end if;
      end return;
   end Units;

   function Number_Text (Bits : Unsigned_64) return String is
      Img : String (1 .. 32);
      L   : Natural;
   begin
      Interpres.Doubles.Image (Bits, Img, L);
      return Img (1 .. L);
   end Number_Text;

   --  Small integers' strings, made once.
   Small_Strings : array (0 .. 1023) of String_Id := [others => 0];

   function Number_String (Bits : Unsigned_64) return String_Id is
      X : constant Long_Float := To_LF (Bits);
   begin
      if X >= 0.0 and then X <= 1023.0 and then X = Long_Float'Floor (X)
        and then Bits /= Interpres.Doubles.Negative_Zero
      then
         declare
            K : constant Natural := Natural (X);
         begin
            if Small_Strings (K) = 0 then
               Intern (H.all, Number_Text (Bits), Small_Strings (K));
            end if;
            return Small_Strings (K);
         end;
      end if;
      declare
         S : String_Id;
      begin
         Make_String (H.all, Number_Text (Bits), S);
         return S;
      end;
   end Number_String;

   --  The atom of a number's text: a property key.
   function Number_Atom (Bits : Unsigned_64) return Atom is
      X : constant Long_Float := To_LF (Bits);
   begin
      if X >= 0.0 and then X <= 1023.0 then
         declare
            A : Atom;
         begin
            Intern (H.all, Number_String (Bits), A);
            return A;
         end;
      end if;
      return Atom_Of (Number_Text (Bits));
   end Number_Atom;

   --  The array index a key names, or -1.
   function Index_Of_String (S : String_Id) return Long_Long_Integer is
      L : constant Natural := Length (H.all, S);
      R : Long_Long_Integer := 0;
   begin
      if L = 0 or else L > 10 then
         return -1;
      end if;
      for K in 1 .. L loop
         declare
            C : constant Code_Unit := Unit (H.all, S, K);
         begin
            if C not in 48 .. 57 or else (K = 1 and then C = 48 and then L > 1) then
               return -1;
            end if;
            R := R * 10 + Long_Long_Integer (C - 48);
         end;
      end loop;
      return (if R < 4_294_967_295 then R else -1);
   end Index_Of_String;

   ------------------------------------------------------------------------
   --  Errors
   ------------------------------------------------------------------------

   procedure Put (O : Object_Id; Key : Atom; V : Value; Enumerable : Boolean := True) is
   begin
      Put_Own (H.all, O, Key, V, Enumerable => Enumerable);
   end Put;

   procedure Throw_Value (V : Value) is
   begin
      if not Pending then
         Pending := True;
         Exc := V;
      end if;
   end Throw_Value;

   function Make_Error (Proto : Object_Id; Message : String) return Value is
      O : Object_Id;
   begin
      New_Object (H.all, Error_Object, Proto, O);
      Put (O, A_Message, New_String (Message), Enumerable => False);
      Put (O, Atom_Of ("stack"), New_String (Message & ASCII.LF & "    at <anonymous>"), Enumerable => False);
      return Obj (O);
   end Make_Error;

   procedure Throw_Type (Message : String) is
   begin
      Throw_Value (Make_Error (Type_Error_Proto, Message));
   end Throw_Type;

   procedure Throw_Range (Message : String) is
   begin
      Throw_Value (Make_Error (Range_Error_Proto, Message));
   end Throw_Range;

   No_Super : constant String :=
     "Must call super constructor in derived class before accessing 'this' or returning from derived constructor";

   procedure Throw_Reference (Message : String) is
   begin
      Throw_Value (Make_Error (Reference_Error_Proto, Message));
   end Throw_Reference;

   --  Which of the heap's tables is full, for the out-of-memory message.
   function Full_Table return String is
   begin
      return (if H.Obj_Count >= Max_Objects - 1 then " (objects)"
              elsif H.Slot_Count >= Max_Slots - 1024 then " (slots)"
              elsif H.Shape_Count >= Max_Shapes - 1 then " (shapes)"
              elsif H.Str_Count >= Max_Strings - 1 then " (strings)"
              elsif H.Unit_Count >= Max_Units - 65_536 then " (string units)"
              elsif H.Ctx_Count >= Max_Contexts - 1 then " (contexts)"
              else "");
   end Full_Table;

   procedure Out_Of_Memory is
   begin
      Fatal := True;
      Fatal_Status := Interpres.VM.Out_Of_Memory;
      Pending := True;
      Exc := Undefined_Value;
   end Out_Of_Memory;

   function Is_Symbol_Key (A : Atom) return Boolean is
     (A /= 0 and then Length (H.all, A) = 3 and then Unit (H.all, A, 1) = 16#FFFE#);

   function Symbol_Of_Key (A : Atom) return Natural is
     (Natural (Unit (H.all, A, 2)) + 65_536 * Natural (Unit (H.all, A, 3)));

   function Symbol_Text (N : Natural) return String is
     ("Symbol(" & (if Symbols (N).Has_Desc then To_UTF8 (H.all, Symbols (N).Desc) else "") & ")");

   function Atom_Text (A : Atom) return String is
     (if Is_Symbol_Key (A) then Symbol_Text (Symbol_Of_Key (A)) else To_UTF8 (H.all, A));

   procedure New_Symbol (Desc : String_Id; Has_Desc : Boolean; V : out Value) is
      S : String_Id;
      A : Atom;
   begin
      if Symbol_Count = Max_Symbols then
         Out_Of_Memory;
         V := Undefined_Value;
         return;
      end if;
      Symbol_Count := Symbol_Count + 1;
      Make_String (H.all, Unit_Array'[16#FFFE#, Code_Unit (Symbol_Count mod 65_536),
                                      Code_Unit (Symbol_Count / 65_536)], S);
      Intern (H.all, S, A);
      Symbols (Symbol_Count) := (Desc => Desc, Has_Desc => Has_Desc, Key => A, Registered => False);
      V := (Symbol_Value, Unsigned_64 (Symbol_Count));
   end New_Symbol;

   ------------------------------------------------------------------------
   --  Calls (the bodies follow the property code, which needs them)
   ------------------------------------------------------------------------

   type Value_Array is array (Positive range <>) of Value;
   No_Args : constant Value_Array (1 .. 0) := [others => Undefined_Value];

   procedure Call_Value (F : Value; This : Value; Args : Value_Array; R : out Value);

   ------------------------------------------------------------------------
   --  Natives: their numbers and names (the bodies are in the separate unit)
   ------------------------------------------------------------------------

   type Native_Id is
     (N_None,
      N_Console_Log,
      N_Object, N_Object_Keys, N_Object_Values, N_Object_Entries, N_Object_Assign, N_Object_Create,
      N_Object_Get_Proto, N_Object_Set_Proto, N_Object_Define_Property, N_Object_Freeze, N_Object_Is_Frozen,
      N_Object_Get_Own_Names, N_Object_From_Entries, N_Object_Is,
      N_Proto_Get_Proto, N_Proto_Set_Proto,
      N_Proto_Has_Own, N_Proto_To_String, N_Proto_Value_Of, N_Proto_Is_Prototype_Of, N_Proto_Property_Is_Enumerable,
      N_Function, N_Function_Call, N_Function_Apply, N_Function_Bind, N_Function_To_String,
      N_Array, N_Array_Is_Array, N_Array_From, N_Array_Of,
      N_Array_Push, N_Array_Pop, N_Array_Shift, N_Array_Unshift, N_Array_Slice, N_Array_Splice, N_Array_Concat,
      N_Array_Join, N_Array_Reverse, N_Array_Index_Of, N_Array_Last_Index_Of, N_Array_Includes, N_Array_Map,
      N_Array_Filter, N_Array_For_Each, N_Array_Reduce, N_Array_Reduce_Right, N_Array_Some, N_Array_Every,
      N_Array_Find, N_Array_Find_Index, N_Array_Find_Last, N_Array_Find_Last_Index, N_Array_Sort, N_Array_Fill,
      N_Array_To_String, N_Array_Flat, N_Array_Flat_Map, N_Array_At, N_Array_Keys, N_Array_Values,
      N_Array_Entries,
      N_String, N_String_From_Char_Code, N_String_From_Code_Point,
      N_Str_Char_At, N_Str_Char_Code_At, N_Str_Code_Point_At, N_Str_Index_Of, N_Str_Last_Index_Of,
      N_Str_Includes, N_Str_Starts_With, N_Str_Ends_With, N_Str_Slice, N_Str_Substring, N_Str_Substr,
      N_Str_To_Upper, N_Str_To_Lower, N_Str_Trim, N_Str_Trim_Start, N_Str_Trim_End, N_Str_Split, N_Str_Repeat,
      N_Str_Pad_Start, N_Str_Pad_End, N_Str_Concat, N_Str_To_String, N_Str_At, N_Str_Replace,
      N_Str_Replace_All, N_Str_Locale_Compare, N_Str_Normalize,
      N_BigInt, N_BigInt_As_Int_N, N_BigInt_As_Uint_N, N_BigInt_To_String, N_BigInt_Value_Of,
      N_BigInt_To_Locale_String,
      N_Number, N_Number_Is_Integer, N_Number_Is_Safe_Integer, N_Number_Is_Finite, N_Number_Is_NaN,
      N_Num_To_String, N_Num_To_Fixed, N_Num_Value_Of,
      N_Boolean, N_Bool_To_String, N_Bool_Value_Of,
      N_Parse_Int, N_Parse_Float, N_Is_NaN, N_Is_Finite,
      N_Math_Abs, N_Math_Floor, N_Math_Ceil, N_Math_Round, N_Math_Trunc, N_Math_Sign, N_Math_Sqrt, N_Math_Cbrt,
      N_Math_Pow, N_Math_Min, N_Math_Max, N_Math_Sin, N_Math_Cos, N_Math_Tan, N_Math_Asin, N_Math_Acos,
      N_Math_Atan, N_Math_Atan2, N_Math_Exp, N_Math_Log, N_Math_Log2, N_Math_Log10, N_Math_Random,
      N_Math_Hypot, N_Math_Fround, N_Math_Imul, N_Math_Clz32, N_Math_Sinh, N_Math_Cosh, N_Math_Tanh,
      N_Math_Log1p, N_Math_Expm1,
      N_Error, N_Type_Error, N_Range_Error, N_Reference_Error, N_Syntax_Error, N_Eval_Error, N_URI_Error,
      N_Aggregate_Error, N_Encode_URI, N_Encode_URI_Component, N_Decode_URI, N_Decode_URI_Component, N_Read_File,
      N_Error_To_String,
      N_JSON_Stringify, N_JSON_Parse,
      N_Date_Now, N_Performance_Now,
      N_Iterator_Next, N_Iterator_Self,
      N_Symbol, N_Symbol_For, N_Symbol_Key_For, N_Symbol_To_String, N_Symbol_Value_Of, N_Symbol_Description,
      N_String_Iterator,
      N_Map, N_Set, N_Weak_Map, N_Weak_Set, N_Coll_Get, N_Coll_Set, N_Coll_Add, N_Coll_Has, N_Coll_Delete,
      N_Coll_Clear, N_Coll_Size, N_Coll_For_Each, N_Coll_Keys, N_Coll_Values, N_Coll_Entries,
      N_Object_Get_Own_Symbols, N_Object_Has_Own,
      N_Object_Get_Own_Descriptor, N_Object_Get_Own_Descriptors, N_Object_Define_Properties, N_Object_Seal,
      N_Object_Is_Sealed, N_Object_Prevent_Extensions, N_Object_Is_Extensible,
      N_Reflect_Apply, N_Reflect_Construct, N_Reflect_Define_Property, N_Reflect_Delete_Property, N_Reflect_Get,
      N_Reflect_Get_Own_Descriptor, N_Reflect_Get_Proto, N_Reflect_Has, N_Reflect_Is_Extensible,
      N_Reflect_Own_Keys, N_Reflect_Prevent_Extensions, N_Reflect_Set, N_Reflect_Set_Proto,
      N_Str_Is_Well_Formed, N_Str_To_Well_Formed,
      N_Binding_Get, N_Export_Get,
      N_Gen_Next, N_Gen_Return, N_Gen_Throw,
      N_Promise, N_Promise_Then, N_Promise_Catch, N_Promise_Finally, N_Promise_Resolve_S, N_Promise_Reject_S,
      N_Promise_All, N_Promise_All_Settled, N_Promise_Race, N_Promise_Any, N_Promise_With_Resolvers,
      N_Resolve_Fn, N_Reject_Fn, N_Async_Ful, N_Async_Rej, N_Finally_Ful, N_Finally_Rej, N_All_Elem,
      N_Set_Timeout, N_Set_Interval, N_Clear_Timer, N_Queue_Microtask, N_Set_Immediate,
      N_Timer_Unref, N_Timer_Ref, N_Timer_Has_Ref,
      N_Date, N_Date_UTC, N_Date_Parse, N_Date_Get_Time, N_Date_Value_Of, N_Date_TZ_Offset, N_Date_Set_Time,
      N_Date_To_ISO, N_Date_To_JSON, N_Date_To_String, N_Date_To_Date_String, N_Date_To_Time_String,
      N_Date_To_UTC_String, N_Date_To_Locale_String, N_Date_To_Locale_Date_String,
      N_Date_To_Locale_Time_String, N_Date_To_Primitive, N_Date_Get_Year, N_Date_Get_Full_Year,
      N_Date_Get_Month, N_Date_Get_Date, N_Date_Get_Day, N_Date_Get_Hours, N_Date_Get_Minutes,
      N_Date_Get_Seconds, N_Date_Get_Milliseconds, N_Date_Get_UTC_Full_Year, N_Date_Get_UTC_Month,
      N_Date_Get_UTC_Date, N_Date_Get_UTC_Day, N_Date_Get_UTC_Hours, N_Date_Get_UTC_Minutes,
      N_Date_Get_UTC_Seconds, N_Date_Get_UTC_Milliseconds, N_Date_Set_Full_Year, N_Date_Set_Month,
      N_Date_Set_Date, N_Date_Set_Hours, N_Date_Set_Minutes, N_Date_Set_Seconds, N_Date_Set_Milliseconds,
      N_Date_Set_UTC_Full_Year, N_Date_Set_UTC_Month, N_Date_Set_UTC_Date, N_Date_Set_UTC_Hours,
      N_Date_Set_UTC_Minutes, N_Date_Set_UTC_Seconds, N_Date_Set_UTC_Milliseconds, N_Zone_Offset,
      N_RegExp, N_RegExp_Exec, N_RegExp_Test, N_RegExp_To_String, N_RegExp_Source, N_RegExp_Flags,
      N_RegExp_Global, N_RegExp_Ignore_Case, N_RegExp_Multiline, N_RegExp_Dot_All, N_RegExp_Unicode,
      N_RegExp_Sticky, N_RegExp_Has_Indices, N_RegExp_Unicode_Sets, N_RegExp_Sym_Match, N_RegExp_Sym_Match_All,
      N_RegExp_Sym_Replace, N_RegExp_Sym_Search, N_RegExp_Sym_Split, N_Str_Match, N_Str_Match_All, N_Str_Search);

   procedure Call_Native
     (Id : Native_Id; This : Value; First : Natural; Argc : Natural; Construct : Boolean; R : out Value);
   procedure Install_Globals;

   ------------------------------------------------------------------------
   --  Properties
   ------------------------------------------------------------------------

   procedure Get (V : Value; Key : Atom; R : out Value);

   --  The lazily made properties of functions: prototype, name, length.
   procedure Function_Special (O : Object_Id; Key : Atom; R : out Value; Found : out Boolean) is
      X : Object renames H.Objects (O);
   begin
      Found := False;
      R := Undefined_Value;
      if Key = A_Length then
         Found := not X.No_Length;
         if not Found then
            return;
         end if;
         if X.Class = Script_Function then
            R := Int_Value (Long_Long_Integer (Pg.Funcs (X.Code).Length));
         elsif X.Class = Native_Function then
            R := Int_Value (Long_Long_Integer (X.Length));
         else
            R := Int_Value (0);
         end if;
      elsif Key = A_Name then
         Found := not X.No_Name;
         if not Found then
            return;
         end if;
         if X.Class = Script_Function then
            R := Str (Pg.Funcs (X.Code).Name);
         elsif X.Class = Native_Function then
            R := Str (X.Code);
         else
            R := Str (A_Empty);
         end if;
      elsif Key = A_Prototype and then X.Class = Script_Function and then not X.Is_Arrow
        and then (not Pg.Funcs (X.Code).Is_Method or else Pg.Funcs (X.Code).Is_Generator)
        and then (Pg.Funcs (X.Code).Is_Generator or else not Pg.Funcs (X.Code).Is_Async)
      then
         declare
            P : Object_Id;
         begin
            New_Object (H.all, Ordinary, (if Pg.Funcs (X.Code).Is_Generator then Generator_Proto else Object_Proto), P);
            if not Pg.Funcs (X.Code).Is_Generator then
               Add_Own (H.all, P, A_Constructor, Obj (O), Enumerable => False);
            end if;
            Add_Own (H.all, O, A_Prototype, Obj (P), Enumerable => False, Configurable => False);
            R := Obj (P);
            Found := True;
         end;
      end if;
   end Function_Special;

   --  Give O a slot for Key when that is a function's property not made yet,
   --  before it is changed: it has attributes to keep.
   procedure Make_Special (O : Object_Id; Key : Atom) is
      Slot  : Slot_Index;
      E     : Shape_Id;
      V     : Value;
      Found : Boolean;
   begin
      if H.Objects (O).Class in Script_Function | Native_Function | Bound_Function
        and then (Key = A_Prototype or else Key = A_Name or else Key = A_Length)
      then
         Find_Own (H.all, O, Key, Slot, E);
         if Slot = 0 then
            Function_Special (O, Key, V, Found);   --  (this makes a prototype's slot)
            if Found and then Key /= A_Prototype then
               Add_Own (H.all, O, Key, V, Enumerable => False, Writable => False,
                        Configurable => not H.Objects (O).Sealed);
            end if;
         end if;
      end if;
   end Make_Special;

   --  Key is a read-only property O has without a slot: a function's name or
   --  length, still the lazily made one, or a String object's length.
   function Is_Fixed (O : Object_Id; Key : Atom) return Boolean is
     ((H.Objects (O).Class = String_Object and then Key = A_Length)
      or else (H.Objects (O).Class in Script_Function | Native_Function | Bound_Function
               and then ((Key = A_Name and then not H.Objects (O).No_Name)
                         or else (Key = A_Length and then not H.Objects (O).No_Length))));

   --  The own property Key of O, without the prototype chain.
   procedure Get_Own (O : Object_Id; Key : Atom; This : Value; R : out Value; Found : out Boolean) is
      Slot : Slot_Index;
      E    : Shape_Id;
   begin
      Find_Own (H.all, O, Key, Slot, E);
      if Slot /= 0 and then H.Slots (Slot).Kind /= Empty then
         Found := True;
         if H.Shapes (E).Accessor then
            declare
               Pair : constant Object_Id := Oid (H.Slots (Slot));
               G    : constant Object_Id := H.Objects (Pair).Target;
            begin
               if G = 0 then
                  R := Undefined_Value;
               else
                  Call_Value (Obj (G), This, No_Args, R);
               end if;
            end;
         else
            R := H.Slots (Slot);
         end if;
         return;
      end if;
      Found := False;
      R := Undefined_Value;
      case H.Objects (O).Class is
         when Array_Object | Arguments_Object =>
            if Key = A_Length then
               Found := True;
               R := Int_Value (Long_Long_Integer (H.Objects (O).Length));
            else
               declare
                  I : constant Long_Long_Integer := Index_Of_String (Key);
               begin
                  if I >= 0 and then I < Long_Long_Integer (H.Objects (O).Length) then
                     R := Element (H.all, O, Natural (I));
                     Found := R.Kind /= Empty;
                     if not Found then
                        R := Undefined_Value;
                     end if;
                  end if;
               end;
            end if;
         when Script_Function | Native_Function | Bound_Function =>
            Function_Special (O, Key, R, Found);
         when String_Object =>
            if Key = A_Length then
               Found := True;
               R := Int_Value (Long_Long_Integer (Length (H.all, Sid (H.Objects (O).This_Value))));
            else
               declare
                  S : constant String_Id := Sid (H.Objects (O).This_Value);
                  I : constant Long_Long_Integer := Index_Of_String (Key);
               begin
                  if I >= 0 and then I < Long_Long_Integer (Length (H.all, S)) then
                     Found := True;
                     R := Str (Unit_String (Unit (H.all, S, Natural (I) + 1)));
                  end if;
               end;
            end if;
         when others =>
            null;
      end case;
   end Get_Own;

   procedure Get_From (O0 : Object_Id; Key : Atom; This : Value; R : out Value) is
      O     : Object_Id := O0;
      Found : Boolean;
   begin
      while O /= 0 loop
         Get_Own (O, Key, This, R, Found);
         if Found then
            return;
         end if;
         O := H.Objects (O).Proto;
      end loop;
      R := Undefined_Value;
   end Get_From;

   procedure Get (V : Value; Key : Atom; R : out Value) is
   begin
      case V.Kind is
         when Object_Value =>
            Get_From (Oid (V), Key, V, R);
         when String_Value =>
            if Key = A_Length then
               R := Int_Value (Long_Long_Integer (Length (H.all, Sid (V))));
               return;
            end if;
            declare
               I : constant Long_Long_Integer := Index_Of_String (Key);
            begin
               if I >= 0 then
                  if I < Long_Long_Integer (Length (H.all, Sid (V))) then
                     R := New_Units ([1 => Unit (H.all, Sid (V), Positive (I + 1))]);
                  else
                     R := Undefined_Value;
                  end if;
                  return;
               end if;
            end;
            Get_From (String_Proto, Key, V, R);
         when Number_Value =>
            Get_From (Number_Proto, Key, V, R);
         when Boolean_Value =>
            Get_From (Boolean_Proto, Key, V, R);
         when Symbol_Value =>
            Get_From (Symbol_Proto, Key, V, R);
         when BigInt_Value =>
            Get_From (BigInt_Proto, Key, V, R);
         when Undefined | Null_Kind | Empty =>
            Throw_Type ("Cannot read properties of " & (if V.Kind = Null_Kind then "null" else "undefined")
                        & " (reading '" & Atom_Text (Key) & "')");
            R := Undefined_Value;
      end case;
   end Get;

   --  Set O's property Key to X (the assignment's [[Set]]).
   --  How a message names an object: #<Ctor>, or [object Array].
   function Object_Label (O : Object_Id) return String is
      P : constant Object_Id := H.Objects (O).Proto;
      C, N  : Value;
      Found : Boolean;
   begin
      if H.Objects (O).Class = Array_Object then
         return "[object Array]";
      end if;
      if P /= 0 then
         Get_Own (P, A_Constructor, Obj (P), C, Found);
         if Found and then C.Kind = Object_Value then
            Get_Own (Oid (C), A_Name, C, N, Found);
            if Found and then N.Kind = String_Value and then Length (H.all, Sid (N)) > 0 then
               return "#<" & To_UTF8 (H.all, Sid (N)) & ">";
            end if;
         end if;
      end if;
      return "#<Object>";
   end Object_Label;

   --  O has an own named property Key (an array element with attributes is one).
   function Has_Own_Named (O : Object_Id; Key : Atom) return Boolean is
      Slot : Slot_Index;
      E    : Shape_Id;
   begin
      Find_Own (H.all, O, Key, Slot, E);
      return Slot /= 0 and then H.Slots (Slot).Kind /= Empty;
   end Has_Own_Named;

   --  Ok is False when it could not be set (and then Strict throws).
   procedure Try_Set (V : Value; Key : Atom; X : Value; Strict : Boolean; Ok : out Boolean) is
      O    : Object_Id;
      Slot : Slot_Index;
      E    : Shape_Id;
   begin
      Ok := True;
      if V.Kind /= Object_Value then
         if V.Kind in Undefined | Null_Kind then
            Throw_Type ("Cannot set properties of " & (if V.Kind = Null_Kind then "null" else "undefined")
                        & " (setting '" & Atom_Text (Key) & "')");
         end if;
         return;
      end if;
      O := Oid (V);
      declare
         C : constant Object_Class := H.Objects (O).Class;
      begin
         if C in Array_Object | Arguments_Object then
            if Key = A_Length and then H.Objects (O).Frozen then
               Ok := False;
               if Strict then
                  Throw_Type ("Cannot assign to read only property 'length' of object '[object Array]'");
               end if;
               return;
            end if;
            if Key = A_Length then
               declare
                  L : constant Unsigned_32 := Interpres.Doubles.To_Uint32 ((if X.Kind = Number_Value then X.P else 0));
               begin
                  if X.Kind /= Number_Value or else LF (X) /= Long_Float (L) then
                     Throw_Range ("Invalid array length");
                     return;
                  end if;
                  if L > Max_Slots then
                     Out_Of_Memory;
                     return;
                  end if;
                  Set_Length (H.all, O, Natural (L));
                  return;
               end;
            end if;
            declare
               I : constant Long_Long_Integer := Index_Of_String (Key);
            begin
               if I >= 0 and then (H.Objects (O).Frozen
                                   or else (not H.Objects (O).Extensible
                                            and then I >= Long_Long_Integer (H.Objects (O).Length)))
               then
                  Ok := False;
                  if Strict then
                     Throw_Type ((if H.Objects (O).Frozen
                                  then "Cannot assign to read only property '" & Atom_Text (Key) & "' of object '"
                                       & Object_Label (O) & "'"
                                  else "Cannot add property " & Atom_Text (Key) & ", object is not extensible"));
                  end if;
                  return;
               end if;
               if I >= 0 and then
                 (I >= Long_Long_Integer (H.Objects (O).Length)
                  or else Element (H.all, O, Natural (I)).Kind /= Empty
                  or else not Has_Own_Named (O, Key))
               then
                  if I > Long_Long_Integer (H.Objects (O).Length) + 1_000_000 then
                     Out_Of_Memory;
                     return;
                  end if;
                  Set_Element (H.all, O, Natural (I), X);
                  if H.Full then
                     Out_Of_Memory;
                  end if;
                  return;
               end if;   --  an element with attributes: a property of its own, below
            end;
         end if;
      end;
      if Key = A_Prototype then
         Make_Special (O, Key);
      end if;
      Find_Own (H.all, O, Key, Slot, E);
      if Slot /= 0 then
         if H.Shapes (E).Accessor and then H.Slots (Slot).Kind /= Empty then
            declare
               Pair : constant Object_Id := Oid (H.Slots (Slot));
               S    : constant Object_Id := H.Objects (Pair).Home;
               R    : Value;
            begin
               if S /= 0 then
                  Call_Value (Obj (S), V, [1 => X], R);
               else
                  Ok := False;
                  if Strict then
                     Throw_Type ("Cannot set property " & Atom_Text (Key) & " which has only a getter");
                  end if;
               end if;
            end;
         elsif H.Shapes (E).Writable then
            H.Slots (Slot) := X;
         else
            Ok := False;
            if Strict then
               Throw_Type ("Cannot assign to read only property '" & Atom_Text (Key) & "' of object '"
                           & Object_Label (O) & "'");
            end if;
         end if;
         return;
      end if;
      --  Not in a slot: a function's own name or length, or a setter or a
      --  read-only property up the chain.
      declare
         P : Object_Id := O;
      begin
         while P /= 0 loop
            Find_Own (H.all, P, Key, Slot, E);
            if Slot = 0 and then Is_Fixed (P, Key) then
               Ok := False;
               if Strict then
                  Throw_Type ("Cannot assign to read only property '" & Atom_Text (Key) & "' of object '"
                     & Object_Label (O) & "'");
               end if;
               return;
            end if;
            if Slot /= 0 and then H.Slots (Slot).Kind /= Empty then
               if H.Shapes (E).Accessor then
                  declare
                     Pair : constant Object_Id := Oid (H.Slots (Slot));
                     S    : constant Object_Id := H.Objects (Pair).Home;
                     R    : Value;
                  begin
                     if S /= 0 then
                        Call_Value (Obj (S), V, [1 => X], R);
                     else
                        Ok := False;
                        if Strict then
                           Throw_Type ("Cannot set property " & Atom_Text (Key) & " which has only a getter");
                        end if;
                     end if;
                  end;
                  return;
               elsif not H.Shapes (E).Writable then
                  Ok := False;
                  if Strict then
                     Throw_Type ("Cannot assign to read only property '" & Atom_Text (Key) & "' of object '"
                        & Object_Label (O) & "'");
                  end if;
                  return;
               end if;
               exit;
            end if;
            P := H.Objects (P).Proto;
         end loop;
      end;
      if not H.Objects (O).Extensible then
         Ok := False;
         if Strict then
            Throw_Type ("Cannot add property " & Atom_Text (Key) & ", object is not extensible");
         end if;
         return;
      end if;
      Add_Own (H.all, O, Key, X);
      if H.Full then
         Out_Of_Memory;
      end if;
   end Try_Set;

   procedure Set (V : Value; Key : Atom; X : Value; Strict : Boolean) is
      Ok : Boolean;
   begin
      Try_Set (V, Key, X, Strict, Ok);
   end Set;

   function To_Boolean (V : Value) return Boolean is
     (case V.Kind is
         when Boolean_Value => V.P /= 0,
         when Number_Value => not (Interpres.Doubles.Is_Zero (V.P) or else Interpres.Doubles.Is_NaN (V.P)),
         when String_Value => Length (H.all, Sid (V)) /= 0,
         when BigInt_Value => not Interpres.Bignum.Is_Zero (Big_Of (V)),
         when Object_Value | Symbol_Value => True,
         when others => False);

   ------------------------------------------------------------------------
   --  Conversions (7.1)
   ------------------------------------------------------------------------

   type Hint_Kind is (Hint_Default, Hint_Number, Hint_String);

   --  OrdinaryToPrimitive (7.1.1.1): toString then valueOf, or the reverse.
   procedure To_Primitive_Ordinary (V : Value; Prefer_String : Boolean; R : out Value) is
   begin
      for Pass in 1 .. 2 loop
         declare
            Name : constant Atom := (if Prefer_String = (Pass = 1) then A_To_String else A_Value_Of);
            M    : Value;
         begin
            Get (V, Name, M);
            if Pending then
               R := Undefined_Value;
               return;
            end if;
            if Is_Callable (M) then
               Call_Value (M, V, No_Args, R);
               if Pending or else R.Kind /= Object_Value then
                  return;
               end if;
            end if;
         end;
      end loop;
      Throw_Type ("Cannot convert object to primitive value");
      R := Undefined_Value;
   end To_Primitive_Ordinary;

   --  ToPrimitive (7.1.1).
   procedure To_Primitive_Hint (V : Value; Hint : Hint_Kind; R : out Value) is
   begin
      if V.Kind /= Object_Value then
         R := V;
         return;
      end if;
      declare
         E : Value;
      begin
         Get (V, A_To_Primitive, E);
         if Pending then
            R := Undefined_Value;
            return;
         end if;
         if Is_Callable (E) then
            Call_Value (E, V, [1 => New_String ((case Hint is when Hint_String => "string",
                                                 when Hint_Number => "number", when Hint_Default => "default"))], R);
            if not Pending and then R.Kind = Object_Value then
               Throw_Type ("Cannot convert object to primitive value");
            end if;
            return;
         end if;
      end;
      To_Primitive_Ordinary (V, Hint = Hint_String, R);
   end To_Primitive_Hint;

   procedure To_Primitive (V : Value; Prefer_String : Boolean; R : out Value) is
   begin
      To_Primitive_Hint (V, (if Prefer_String then Hint_String else Hint_Default), R);
   end To_Primitive;

   function Is_Space (C : Code_Unit) return Boolean is
     (C in 9 .. 13 | 32 | 160 | 16#1680# | 16#2000# .. 16#200A# | 16#2028# | 16#2029# | 16#202F# | 16#205F#
         | 16#3000# | 16#FEFF#);

   --  StringToNumber (7.1.4.1.1).
   function String_To_Number (S : String_Id) return Value is
      U     : constant Unit_Array := Units (S);
      First : Natural := U'First;
      Last  : Natural := U'Last;
   begin
      while First <= Last and then Is_Space (U (First)) loop
         First := First + 1;
      end loop;
      while Last >= First and then Is_Space (U (Last)) loop
         Last := Last - 1;
      end loop;
      if First > Last then
         return Int_Value (0);
      end if;
      declare
         T    : Text (1 .. Last - First + 1);
         Neg  : Boolean := False;
         I    : Positive := 1;
         Bits : Interpres.Numbers.Double_Bits;
         Legacy : Boolean;
         R    : Interpres.Numbers.Number_Status;
         use type Interpres.Numbers.Number_Status;
      begin
         for K in T'Range loop
            if U (First + K - 1) > 127 then
               return NaN_Value;
            end if;
            T (K) := Byte (U (First + K - 1));
         end loop;
         if T (1) = Character'Pos ('+') or else T (1) = Character'Pos ('-') then
            Neg := T (1) = Character'Pos ('-');
            I := 2;
            if I > T'Last then
               return NaN_Value;
            end if;
            --  A sign only before a decimal.
            if T'Last >= I + 1 and then T (I) = Character'Pos ('0')
              and then T (I + 1) in Character'Pos ('x') | Character'Pos ('X') | Character'Pos ('o')
                                  | Character'Pos ('O') | Character'Pos ('b') | Character'Pos ('B')
            then
               return NaN_Value;
            end if;
         end if;
         declare
            W : String (1 .. T'Last - I + 1);
         begin
            for K in W'Range loop
               W (K) := Character'Val (T (I + K - 1));
            end loop;
            if W = "Infinity" then
               return (Number_Value, (if Neg then Interpres.Doubles.Negative_Infinity else Interpres.Doubles.Infinity));
            end if;
            for C of W loop
               if C not in '0' .. '9' | '.' | 'e' | 'E' | '+' | '-' | 'x' | 'X' | 'o' | 'O' | 'b' | 'B'
                 | 'a' .. 'd' | 'f' | 'A' .. 'D' | 'F'
               then
                  return NaN_Value;
               end if;
            end loop;
            --  What the literal reader lets by: a prefix, a point or an
            --  exponent with no digits.
            if W'Last >= 2 and then W (1) = '0' and then W (2) in 'x' | 'X' | 'o' | 'O' | 'b' | 'B' then
               if W'Last = 2 then
                  return NaN_Value;
               end if;
            elsif W (W'Last) not in '0' .. '9' | '.'
              or else not (W (1) in '0' .. '9' or else (W'Last >= 2 and then W (1) = '.' and then W (2) in '0' .. '9'))
            then
               return NaN_Value;
            end if;
            --  Leading zeros are decimal here, never legacy octal.
            declare
               J : Positive := 1;
            begin
               while J < W'Last and then W (J) = '0' and then W (J + 1) in '0' .. '9' loop
                  J := J + 1;
               end loop;
               declare
                  V : Text (1 .. W'Last - J + 1);
               begin
                  for K in V'Range loop
                     V (K) := Character'Pos (W (J + K - 1));
                  end loop;
                  Interpres.Numbers.Numeric_Value (V, 1, V'Last, Bits, Legacy, R);
                  if R /= Interpres.Numbers.Ok or else Legacy then
                     return NaN_Value;
                  end if;
                  --  A number literal's full text must have been one number.
                  return (Number_Value, (if Neg then Interpres.Doubles.Negate (Bits) else Bits));
               end;
            end;
         end;
      end;
   end String_To_Number;

   procedure To_Number (V : Value; R : out Value) is
   begin
      case V.Kind is
         when Number_Value => R := V;
         when Undefined | Empty => R := NaN_Value;
         when Null_Kind => R := Int_Value (0);
         when Boolean_Value => R := Int_Value (Long_Long_Integer (V.P));
         when String_Value => R := String_To_Number (Sid (V));
         when Symbol_Value =>
            Throw_Type ("Cannot convert a Symbol value to a number");
            R := NaN_Value;
         when BigInt_Value =>
            Throw_Type ("Cannot convert a BigInt value to a number");
            R := NaN_Value;
         when Object_Value =>
            declare
               P : Value;
            begin
               To_Primitive_Hint (V, Hint_Number, P);
               if Pending then
                  R := NaN_Value;
               else
                  To_Number (P, R);
               end if;
            end;
      end case;
   end To_Number;

   procedure To_String (V : Value; R : out String_Id) is
   begin
      case V.Kind is
         when String_Value => R := Sid (V);
         when Number_Value => R := Number_String (V.P);
         when Undefined | Empty => R := A_Undefined;
         when Null_Kind => R := A_Null;
         when Boolean_Value => R := (if V.P /= 0 then A_True else A_False);
         when Symbol_Value =>
            Throw_Type ("Cannot convert a Symbol value to a string");
            R := A_Empty;
         when BigInt_Value =>
            R := Sid (New_String (Interpres.Bignum.Image (Big_Of (V))));
         when Object_Value =>
            declare
               P : Value;
            begin
               To_Primitive (V, True, P);
               if Pending then
                  R := A_Empty;
               else
                  To_String (P, R);
               end if;
            end;
      end case;
   end To_String;

   procedure To_Key (V : Value; A : out Atom) is
      S : String_Id;
   begin
      if V.Kind = Symbol_Value then
         A := Symbols (Natural (V.P)).Key;
         return;
      elsif V.Kind = Object_Value then
         declare
            P : Value;
         begin
            To_Primitive (V, True, P);
            if Pending then
               A := A_Empty;
            else
               To_Key (P, A);
            end if;
            return;
         end;
      end if;
      if V.Kind = String_Value and then H.Strings (Sid (V)).Interned then
         A := Sid (V);
         return;
      elsif V.Kind = Number_Value then
         A := Number_Atom (V.P);
         return;
      end if;
      To_String (V, S);
      Intern (H.all, S, A);
   end To_Key;

   function To_Signed is new Ada.Unchecked_Conversion (Unsigned_32, Integer_32);
   function To_Word is new Ada.Unchecked_Conversion (Long_Long_Integer, Unsigned_64);

   --  ToInt32 of the number whose bits are P: by the machine's conversion
   --  when it fits a 64-bit integer, else on the bits.
   function Word_Of (P : Unsigned_64) return Unsigned_32 is
     (if To_LF (P) > -2.0**62 and then To_LF (P) < 2.0**62
      then Unsigned_32 (To_Word (Long_Long_Integer (Long_Float'Truncation (To_LF (P)))) and 16#FFFF_FFFF#)
      else Interpres.Doubles.To_Uint32 (P)) with Inline;

   function Int32 (V : Value) return Integer_32 is (To_Signed (Word_Of (V.P))) with Inline;

   procedure To_Int32 (V : Value; R : out Integer_32) is
      N : Value;
   begin
      if V.Kind = Number_Value then
         R := Int32 (V);
      else
         To_Number (V, N);
         R := Int32 (N);
      end if;
   end To_Int32;

   function Type_Name (V : Value) return Atom is
     (case V.Kind is
         when Undefined | Empty => A_Undefined,
         when Null_Kind => A_Object,
         when Boolean_Value => A_Boolean,
         when Number_Value => A_Number,
         when String_Value => A_String,
         when Symbol_Value => A_Symbol,
         when BigInt_Value => A_Bigint,
         when Object_Value => (if Is_Callable (V) then A_Function else A_Object));

   function Strict_Equal (A, B : Value) return Boolean is
   begin
      if A.Kind /= B.Kind then
         return A.Kind in Undefined | Empty and then B.Kind in Undefined | Empty;
      end if;
      case A.Kind is
         when Number_Value => return LF (A) = LF (B);
         when String_Value => return A.P = B.P or else Same_String (H.all, Sid (A), Sid (B));
         when BigInt_Value => return A.P = B.P or else Interpres.Bignum.Compare (Big_Of (A), Big_Of (B)) = 0;
         when Undefined | Null_Kind | Empty => return True;
         when others => return A.P = B.P;
      end case;
   end Strict_Equal;

   function Same_Value (A, B : Value) return Boolean is
     (if A.Kind = Number_Value and then B.Kind = Number_Value
      then Interpres.Doubles.Same_Value (A.P, B.P) else Strict_Equal (A, B));

   function Same_Value_Zero (A, B : Value) return Boolean is
     (if A.Kind = Number_Value and then B.Kind = Number_Value
      then Interpres.Doubles.Same_Value_Zero (A.P, B.P) else Strict_Equal (A, B));

   procedure Loose_Equal (A, B : Value; R : out Boolean) is
   begin
      if A.Kind = B.Kind or else (A.Kind in Undefined | Empty and then B.Kind in Undefined | Empty) then
         R := Strict_Equal (A, B);
      elsif A.Kind in Undefined | Null_Kind | Empty and then B.Kind in Undefined | Null_Kind | Empty then
         R := True;
      elsif A.Kind in Undefined | Null_Kind | Empty or else B.Kind in Undefined | Null_Kind | Empty then
         R := False;
      elsif A.Kind = BigInt_Value or else B.Kind = BigInt_Value then
         --  7.2.14, steps 6-7 and 12-13: BigInt against a number or a string.
         declare
            Big   : constant Value := (if A.Kind = BigInt_Value then A else B);
            Other : constant Value := (if A.Kind = BigInt_Value then B else A);
         begin
            case Other.Kind is
               when Number_Value =>
                  R := LF (Other) = LF (Other) and then abs LF (Other) <= Long_Float'Last
                    and then Interpres.Bignum.Compare (Big_Of (Big), LF (Other)) = 0;
               when String_Value =>
                  declare
                     Ok : Boolean;
                     X  : constant Interpres.Bignum.Big := Interpres.Bignum.Parse (Units (Sid (Other)), Ok);
                  begin
                     R := Ok and then Interpres.Bignum.Compare (Big_Of (Big), X) = 0;
                  end;
               when Boolean_Value =>
                  Loose_Equal (Big, Int_Value (Long_Long_Integer (Other.P)), R);
               when Object_Value =>
                  declare
                     P : Value;
                  begin
                     To_Primitive (Other, False, P);
                     if Pending then
                        R := False;
                     else
                        Loose_Equal (Big, P, R);
                     end if;
                  end;
               when others =>
                  R := False;
            end case;
         end;
      elsif A.Kind = Number_Value and then B.Kind = String_Value then
         R := LF (A) = LF (String_To_Number (Sid (B)));
      elsif A.Kind = String_Value and then B.Kind = Number_Value then
         R := LF (String_To_Number (Sid (A))) = LF (B);
      elsif A.Kind = Boolean_Value then
         Loose_Equal (Int_Value (Long_Long_Integer (A.P)), B, R);
      elsif B.Kind = Boolean_Value then
         Loose_Equal (A, Int_Value (Long_Long_Integer (B.P)), R);
      elsif A.Kind /= Object_Value and then B.Kind /= Object_Value then
         R := False;   --  a symbol against a number or a string
      elsif A.Kind = Object_Value then
         declare
            P : Value;
         begin
            To_Primitive (A, False, P);
            if Pending then
               R := False;
            else
               Loose_Equal (P, B, R);
            end if;
         end;
      else
         declare
            P : Value;
         begin
            To_Primitive (B, False, P);
            if Pending then
               R := False;
            else
               Loose_Equal (A, P, R);
            end if;
         end;
      end if;
   end Loose_Equal;

   --  A < B (7.2.13): True, False, or undefined (either NaN) as False.
   procedure Less_Than (A0, B0 : Value; Left_First : Boolean; R : out Value) is
      A, B : Value;
   begin
      if Left_First then
         To_Primitive_Hint (A0, Hint_Number, A);
         To_Primitive_Hint (B0, Hint_Number, B);
      else
         To_Primitive_Hint (B0, Hint_Number, B);
         To_Primitive_Hint (A0, Hint_Number, A);
      end if;
      if Pending then
         R := Undefined_Value;
         return;
      end if;
      if A.Kind = String_Value and then B.Kind = String_Value then
         R := Bool (Less_String (H.all, Sid (A), Sid (B)));
      elsif A.Kind = BigInt_Value or else B.Kind = BigInt_Value then
         --  7.2.13, steps 3-4 and 11: a BigInt against a BigInt, a string or a number.
         declare
            use Interpres.Bignum;

            --  X as a BigInt or a number; Ok False for a string that is neither.
            procedure Numeric (X : Value; N : out Value; Ok : out Boolean) is
            begin
               Ok := True;
               if X.Kind = String_Value then
                  declare
                     BX : constant Big := Parse (Units (Sid (X)), Ok);
                  begin
                     N := (if Ok then New_Big (BX) else Undefined_Value);
                  end;
               elsif X.Kind = BigInt_Value then
                  N := X;
               else
                  To_Number (X, N);
               end if;
            end Numeric;

            X, Y     : Value;
            OX, OY   : Boolean;
         begin
            Numeric (A, X, OX);
            Numeric (B, Y, OY);
            if Pending or else not OX or else not OY then
               R := Undefined_Value;
            elsif X.Kind = BigInt_Value and then Y.Kind = BigInt_Value then
               R := Bool (Compare (Big_Of (X), Big_Of (Y)) < 0);
            elsif X.Kind = BigInt_Value then
               if LF (Y) /= LF (Y) then
                  R := Undefined_Value;
               elsif LF (Y) > Long_Float'Last then
                  R := True_Value;
               elsif LF (Y) < -Long_Float'Last then
                  R := False_Value;
               else
                  R := Bool (Compare (Big_Of (X), LF (Y)) < 0);
               end if;
            else
               if LF (X) /= LF (X) then
                  R := Undefined_Value;
               elsif LF (X) > Long_Float'Last then
                  R := False_Value;
               elsif LF (X) < -Long_Float'Last then
                  R := True_Value;
               else
                  R := Bool (Compare (Big_Of (Y), LF (X)) > 0);
               end if;
            end if;
         end;
      else
         declare
            X, Y : Value;
         begin
            To_Number (A, X);
            To_Number (B, Y);
            if Interpres.Doubles.Is_NaN (X.P) or else Interpres.Doubles.Is_NaN (Y.P) then
               R := Undefined_Value;
            else
               R := Bool (LF (X) < LF (Y));
            end if;
         end;
      end if;
   end Less_Than;

   --  A BigInt operator (6.1.6.2) on A and B, which must both be BigInts.
   procedure Big_Arith (Code : Op; A, B : Value; R : out Value) is
      use Interpres.Bignum;
   begin
      R := Undefined_Value;
      if A.Kind /= BigInt_Value or else B.Kind /= BigInt_Value then
         Throw_Type ("Cannot mix BigInt and other types, use explicit conversions");
         return;
      end if;
      declare
         X : constant Big := Big_Of (A);
         Y : constant Big := Big_Of (B);
      begin
         case Code is
            when Add => R := New_Big (X + Y);
            when Sub => R := New_Big (X - Y);
            when Mul =>
               if Bit_Length (X) + Bit_Length (Y) > 2**30 then
                  Throw_Range ("Maximum BigInt size exceeded");
                  return;
               end if;
               R := New_Big (X * Y);
            when Div | Modulo =>
               if Is_Zero (Y) then
                  Throw_Range ("Division by zero");
                  return;
               end if;
               R := New_Big ((if Code = Div then Quot (X, Y) else Remainder (X, Y)));
            when Exp =>
               if Y.Neg then
                  Throw_Range ("Exponent must be positive");
                  return;
               end if;
               if Is_Zero (X) or else (X.Len = 1 and then X.M (1) = 1) then
                  R := New_Big ((if Is_Zero (Y) then Make (1)
                                 elsif X.Neg and then Y.Len > 0 and then Y.M (1) mod 2 = 1 then X
                                 elsif X.Neg then -X else X));
                  return;
               end if;
               if Y.Len > 1 or else Long_Long_Integer (Y.M (1)) * Long_Long_Integer (Bit_Length (X)) > 2**30 then
                  Throw_Range ("Maximum BigInt size exceeded");
                  return;
               end if;
               R := New_Big (Power (X, Natural (Y.M (1))));
            when Shl | Sar =>
               declare
                  N : Long_Long_Integer;
               begin
                  if Y.Len > 1 then
                     N := Long_Long_Integer (Natural'Last);
                  else
                     N := (if Y.Len = 0 then 0 else Long_Long_Integer (Y.M (1)));
                  end if;
                  if Y.Neg then
                     N := -N;
                  end if;
                  if Code = Sar then
                     N := -N;
                  end if;
                  if N > 2**30 then
                     Throw_Range ("Maximum BigInt size exceeded");
                     return;
                  end if;
                  R := New_Big (Shift (X, N));
               end;
            when Shr =>
               Throw_Type ("BigInts have no unsigned right shift, use >> instead");
            when Bit_And => R := New_Big (X and Y);
            when Bit_Or => R := New_Big (X or Y);
            when Bit_Xor => R := New_Big (X xor Y);
            when others =>
               Throw_Type ("Cannot mix BigInt and other types, use explicit conversions");
         end case;
      end;
   end Big_Arith;

   --  ToNumeric (7.1.3): a number or a BigInt.
   procedure To_Numeric (V : Value; R : out Value) is
   begin
      if V.Kind in Number_Value | BigInt_Value then
         R := V;
      elsif V.Kind = Object_Value then
         declare
            P : Value;
         begin
            To_Primitive_Hint (V, Hint_Number, P);
            if Pending then
               R := NaN_Value;
            elsif P.Kind = BigInt_Value then
               R := P;
            else
               To_Number (P, R);
            end if;
         end;
      else
         To_Number (V, R);
      end if;
   end To_Numeric;

   procedure Add_Values (A0, B0 : Value; R : out Value) is
      A, B : Value;
   begin
      To_Primitive (A0, False, A);
      To_Primitive (B0, False, B);
      if Pending then
         R := Undefined_Value;
         return;
      end if;
      if A.Kind = String_Value or else B.Kind = String_Value then
         declare
            SA, SB, S : String_Id;
         begin
            To_String (A, SA);
            To_String (B, SB);
            Concat (H.all, SA, SB, S);
            if H.Full then
               Out_Of_Memory;
            end if;
            R := Str (S);
         end;
      elsif A.Kind = BigInt_Value or else B.Kind = BigInt_Value then
         Big_Arith (Add, A, B, R);
      else
         declare
            X, Y : Value;
         begin
            To_Number (A, X);
            To_Number (B, Y);
            R := Num (LF (X) + LF (Y));
         end;
      end if;
   end Add_Values;

   procedure Instance_Of (V, F : Value; R : out Boolean) is
   begin
      R := False;
      if not Is_Callable (F) then
         Throw_Type ("Right-hand side of 'instanceof' is not callable");
         return;
      end if;
      if H.Objects (Oid (F)).Class = Bound_Function then
         Instance_Of (V, Obj (H.Objects (Oid (F)).Target), R);
         return;
      end if;
      if V.Kind /= Object_Value then
         return;
      end if;
      declare
         P : Value;
         O : Object_Id := H.Objects (Oid (V)).Proto;
      begin
         Get (F, A_Prototype, P);
         if Pending then
            return;
         end if;
         if P.Kind /= Object_Value then
            Throw_Type ("Function has non-object prototype in instanceof check");
            return;
         end if;
         while O /= 0 loop
            if O = Oid (P) then
               R := True;
               return;
            end if;
            O := H.Objects (O).Proto;
         end loop;
      end;
   end Instance_Of;

   procedure Define_Own (O : Object_Id; Key : Atom; D : Value; Ok : out Boolean; Throw : Boolean);
   procedure Descriptor (V : Value; Key : Atom; R : out Value);

   function Has_Property (O0 : Object_Id; Key : Atom) return Boolean is
      O     : Object_Id := O0;
      R     : Value;
      Slot  : Slot_Index;
      E     : Shape_Id;
      Found : Boolean;
   begin
      while O /= 0 loop
         Find_Own (H.all, O, Key, Slot, E);
         if Slot /= 0 and then H.Slots (Slot).Kind /= Empty then
            return True;
         end if;
         if H.Objects (O).Class /= Ordinary then
            Get_Own (O, Key, Undefined_Value, R, Found);
            if Found then
               return True;
            end if;
         end if;
         O := H.Objects (O).Proto;
      end loop;
      return False;
   end Has_Property;

   ------------------------------------------------------------------------
   --  Arrays and keys
   ------------------------------------------------------------------------

   procedure New_Array (Count : Natural; O : out Object_Id) is
   begin
      New_Object (H.all, Array_Object, Array_Proto, O);
      if Count > 0 then
         Set_Length (H.all, O, Count);
      end if;
      if H.Full then
         Out_Of_Memory;
      end if;
   end New_Array;

   procedure Push (A : Object_Id; V : Value) is
   begin
      Set_Element (H.all, A, H.Objects (A).Length, V);
      if H.Full then
         Out_Of_Memory;
      end if;
   end Push;

   --  A private name's key (the compiler starts it with U+FFFF).
   function Is_Private (K : Atom) return Boolean is
     (Length (H.all, K) > 0 and then Unit (H.all, K, 1) = 16#FFFF#);

   --  O's own enumerable string keys, in order (integer keys first), into
   --  the array A. With Protos, the chain's too (for-in).
   type Key_Filter is (Strings_Only, Symbols_Only, Strings_And_Symbols);

   procedure Own_Keys (O : Object_Id; A : Object_Id; Enumerable_Only : Boolean := True;
                       Filter : Key_Filter := Strings_Only; With_Length : Boolean := False) is
      Count : Natural := 0;
      S     : Shape_Id := H.Objects (O).Shape;
      Is_Array : constant Boolean := H.Objects (O).Class in Array_Object | Arguments_Object;
   begin
      if Filter = Symbols_Only or else Is_Array then
         null;   --  an array's elements go in with its integer keys, below
      elsif H.Objects (O).Class = String_Object then
         for K in 0 .. Length (H.all, Sid (H.Objects (O).This_Value)) - 1 loop
            Push (A, Str (Number_String (Interpres.Doubles.From_Integer (Long_Long_Integer (K)))));
         end loop;
      end if;
      while S /= 0 and then H.Shapes (S).Key /= 0 loop
         Count := Count + 1;
         S := H.Shapes (S).Parent;
      end loop;
      declare
         Keys  : array (1 .. Count) of Shape_Id;
         Index : array (1 .. Count) of Long_Long_Integer;
         K     : Natural := Count;
      begin
         S := H.Objects (O).Shape;
         while K > 0 loop
            Keys (K) := S;
            Index (K) := Index_Of_String (H.Shapes (S).Key);
            K := K - 1;
            S := H.Shapes (S).Parent;
         end loop;
         --  Integer keys ascending (insertion sort: they are few), then the rest.
         declare
            Ints  : array (1 .. Count) of Natural;
            N     : Natural := 0;
         begin
            for J in 1 .. Count loop
               if Index (J) >= 0
                 and then H.Slots (H.Objects (O).Slots + H.Shapes (Keys (J)).Slot).Kind /= Empty
               then
                  N := N + 1;
                  Ints (N) := J;
                  for M in reverse 2 .. N loop
                     exit when Index (Ints (M - 1)) <= Index (Ints (M));
                     declare
                        T : constant Natural := Ints (M);
                     begin
                        Ints (M) := Ints (M - 1);
                        Ints (M - 1) := T;
                     end;
                  end loop;
               end if;
            end loop;
            if Is_Array and then Filter /= Symbols_Only then
               --  The elements and the integer keys of properties, merged in order.
               declare
                  M : Natural := 1;
               begin
                  for K in 0 .. H.Objects (O).Length - 1 loop
                     while M <= N and then Index (Ints (M)) < Long_Long_Integer (K) loop
                        M := M + 1;
                     end loop;
                     if Element (H.all, O, K).Kind /= Empty then
                        Push (A, Str (Number_String (Interpres.Doubles.From_Integer (Long_Long_Integer (K)))));
                     elsif M <= N and then Index (Ints (M)) = Long_Long_Integer (K) then
                        declare
                           Sh : constant Shape_Id := Keys (Ints (M));
                        begin
                           if (H.Shapes (Sh).Enumerable or else not Enumerable_Only)
                             and then H.Slots (H.Objects (O).Slots + H.Shapes (Sh).Slot).Kind /= Empty
                           then
                              Push (A, Str (H.Shapes (Sh).Key));
                           end if;
                        end;
                     end if;
                  end loop;
               end;
               if With_Length then
                  Push (A, Str (A_Length));
               end if;
            end if;
            for Pass in (if Is_Array then 2 else 1) .. 3 loop
               for J in 1 .. (if Pass = 1 then N else Count) loop
                  declare
                     Sh  : constant Shape_Id := (if Pass = 1 then Keys (Ints (J)) else Keys (J));
                     Key : constant Atom := H.Shapes (Sh).Key;
                     Sym : constant Boolean := Is_Symbol_Key (Key);
                  begin
                     if (case Pass is
                            when 1 => Filter /= Symbols_Only,
                            when 2 => Filter /= Symbols_Only and then Index (J) < 0 and then not Sym,
                            when others => Filter /= Strings_Only and then Sym)
                       and then (H.Shapes (Sh).Enumerable or else not Enumerable_Only)
                       and then not Is_Private (Key)
                       and then H.Slots (H.Objects (O).Slots + H.Shapes (Sh).Slot).Kind /= Empty
                     then
                        Push (A, (if Sym then (Symbol_Value, Unsigned_64 (Symbol_Of_Key (Key))) else Str (Key)));
                     end if;
                  end;
               end loop;
            end loop;
         end;
      end;
   end Own_Keys;

   procedure For_In_Keys (V : Value; A : out Object_Id) is
   begin
      New_Array (0, A);
      if V.Kind = String_Value then
         for K in 0 .. Length (H.all, Sid (V)) - 1 loop
            Push (A, Str (Number_String (Interpres.Doubles.From_Integer (Long_Long_Integer (K)))));
         end loop;
         return;
      end if;
      if V.Kind /= Object_Value then
         return;
      end if;
      Own_Keys (Oid (V), A);
      --  The chain's enumerable keys, unless shadowed.
      declare
         P : Object_Id := H.Objects (Oid (V)).Proto;
      begin
         while P /= 0 loop
            declare
               B : Object_Id;
            begin
               New_Array (0, B);
               Own_Keys (P, B);
               for K in 0 .. H.Objects (B).Length - 1 loop
                  declare
                     Key  : constant Value := Element (H.all, B, K);
                     Seen : Boolean := False;
                  begin
                     for J in 0 .. H.Objects (A).Length - 1 loop
                        if Sid (Element (H.all, A, J)) = Sid (Key) then
                           Seen := True;
                           exit;
                        end if;
                     end loop;
                     if not Seen then
                        Push (A, Key);
                     end if;
                  end;
               end loop;
            end;
            P := H.Objects (P).Proto;
         end loop;
      end;
   end For_In_Keys;

   --  Key, which for-in found in O, is still there (14.7.5.9: a key deleted
   --  before it is reached is not visited).
   function Still_There (O : Object_Id; Key : Atom) return Boolean is
     (Has_Property (O, Key)
      or else (H.Objects (O).Class = String_Object and then Index_Of_String (Key) >= 0));

   --  Delete O's own property Key: Ok is False when it may not be.
   procedure Delete_Property (O : Object_Id; Key : Atom; Ok : out Boolean) is
      X     : Object renames H.Objects (O);
      Slot  : Slot_Index;
      E     : Shape_Id;
      Idx   : constant Long_Long_Integer := Index_Of_String (Key);
      Is_Fn : constant Boolean := X.Class in Script_Function | Native_Function | Bound_Function;
   begin
      Ok := True;
      Find_Own (H.all, O, Key, Slot, E);
      if Slot = 0 and then Is_Fn then
         --  Name, length and prototype, before anything made them.
         declare
            V     : Value;
            Found : Boolean;
         begin
            Function_Special (O, Key, V, Found);
            if Found and then X.Sealed then
               Ok := False;
               return;
            end if;
            Find_Own (H.all, O, Key, Slot, E);   --  (a prototype is made now)
         end;
      end if;
      if Slot /= 0 then
         Ok := H.Shapes (E).Configurable;
         if not Ok then
            return;
         end if;
         Delete_Own (H.all, O, Key);
      elsif X.Class in Array_Object | Arguments_Object and then Idx >= 0
        and then Idx < Long_Long_Integer (X.Length)
      then
         Ok := not (X.Frozen or else X.Sealed);
         if Ok then
            Set_Element (H.all, O, Natural (Idx), Empty_Value);
         end if;
      elsif X.Class in Array_Object | String_Object and then Key = A_Length then
         Ok := False;
      end if;
      if Is_Fn and then Key = A_Name then
         X.No_Name := True;
      elsif Is_Fn and then Key = A_Length then
         X.No_Length := True;
      end if;
   end Delete_Property;

   --  An iterator over V (arrays, strings, arguments, iterators).
   ------------------------------------------------------------------------
   --  Map and Set: the entries in two arrays (keys in Target, values in
   --  Home, 0 for a set; a deleted entry's key is Empty) and an open
   --  table of entry numbers in the slot pool, never more than half full.
   ------------------------------------------------------------------------

   function Value_Hash (V : Value) return Unsigned_32 is
      R : Unsigned_32;
   begin
      case V.Kind is
         when String_Value =>
            Hash_String (H.all, Sid (V), R);
            return R;
         when BigInt_Value =>
            return Unsigned_32 (Interpres.Bignum.Hash (Big_Of (V)) and 16#FFFF_FFFF#);
         when Number_Value =>
            if LF (V) = 0.0 then
               return 0;
            elsif LF (V) /= LF (V) then
               return 1;
            end if;
            return Unsigned_32 (V.P and 16#FFFF_FFFF#) xor Unsigned_32 (Shift_Right (V.P, 32));
         when others =>
            return (Unsigned_32 (Value_Kind'Pos (V.Kind)) * 16#9E37_79B9#) xor Unsigned_32 (V.P and 16#FFFF_FFFF#);
      end case;
   end Value_Hash;

   --  Entry number (1-based) of K in M, or 0.
   function Find_Entry (M : Object_Id; K : Value) return Natural is
      Cap  : constant Natural := H.Objects (M).Table_Cap;
      Keys : constant Object_Id := H.Objects (M).Target;
      B    : Natural;
   begin
      if Cap = 0 then
         return 0;
      end if;
      B := Natural (Value_Hash (K) mod Unsigned_32 (Cap));
      for Probe in 1 .. Cap loop
         declare
            E : constant Value := H.Slots (H.Objects (M).Table + B);
         begin
            exit when E.Kind /= Number_Value;
            declare
               N  : constant Natural := Natural (LF (E));
               KV : constant Value := Element (H.all, Keys, N - 1);
            begin
               if KV.Kind /= Empty and then Same_Value_Zero (KV, K) then
                  return N;
               end if;
            end;
         end;
         B := (B + 1) mod Cap;
      end loop;
      return 0;
   end Find_Entry;

   procedure Table_Insert (M : Object_Id; N : Natural) is
      Cap : constant Natural := H.Objects (M).Table_Cap;
      B   : Natural := Natural (Value_Hash (Element (H.all, H.Objects (M).Target, N - 1)) mod Unsigned_32 (Cap));
   begin
      while H.Slots (H.Objects (M).Table + B).Kind = Number_Value loop
         B := (B + 1) mod Cap;
      end loop;
      H.Slots (H.Objects (M).Table + B) := Int_Value (Long_Long_Integer (N));
   end Table_Insert;

   procedure Rehash (M : Object_Id; Cap : Natural) is
      First : Slot_Index;
      Keys  : constant Object_Id := H.Objects (M).Target;
   begin
      Reserve_Slots (H.all, Cap, First);
      if First = 0 then
         Out_Of_Memory;
         return;
      end if;
      H.Objects (M).Table := First;
      H.Objects (M).Table_Cap := Cap;
      for K in 1 .. H.Objects (Keys).Length loop
         if Element (H.all, Keys, K - 1).Kind /= Empty then
            Table_Insert (M, K);
         end if;
      end loop;
   end Rehash;

   procedure Collection_Init (M : Object_Id; With_Values : Boolean) is
      K, V : Object_Id;
   begin
      New_Array (0, K);
      H.Objects (M).Target := K;
      if With_Values then
         New_Array (0, V);
         H.Objects (M).Home := V;
      end if;
      Rehash (M, 8);
   end Collection_Init;

   procedure Collection_Put (M : Object_Id; K, V : Value) is
      N    : constant Natural := Find_Entry (M, K);
      Keys : constant Object_Id := H.Objects (M).Target;
      Cnt  : Natural;
   begin
      if N /= 0 then
         if H.Objects (M).Home /= 0 then
            Set_Element (H.all, H.Objects (M).Home, N - 1, V);
         end if;
         return;
      end if;
      Cnt := H.Objects (Keys).Length + 1;
      if 2 * Cnt > H.Objects (M).Table_Cap then
         Rehash (M, 4 * Cnt);
         if Pending then
            return;
         end if;
      end if;
      Push (Keys, (if K.Kind = Number_Value and then LF (K) = 0.0 then Num (0.0) else K));
      if H.Objects (M).Home /= 0 then
         Push (H.Objects (M).Home, V);
      end if;
      Table_Insert (M, Cnt);
      H.Objects (M).Size := H.Objects (M).Size + 1;
   end Collection_Put;

   function Collection_Delete (M : Object_Id; K : Value) return Boolean is
      N : constant Natural := Find_Entry (M, K);
   begin
      if N = 0 then
         return False;
      end if;
      Set_Element (H.all, H.Objects (M).Target, N - 1, Empty_Value);
      if H.Objects (M).Home /= 0 then
         Set_Element (H.all, H.Objects (M).Home, N - 1, Undefined_Value);
      end if;
      H.Objects (M).Size := H.Objects (M).Size - 1;
      return True;
   end Collection_Delete;

   procedure Make_Iterator (V : Value; It : out Object_Id) is
   begin
      It := 0;
      if V.Kind = String_Value
        or else (V.Kind = Object_Value and then H.Objects (Oid (V)).Class in Array_Object | Arguments_Object)
      then
         New_Object (H.all, Iterator_Object, Iterator_Proto, It);
         H.Objects (It).This_Value := V;
         H.Objects (It).Native := 0;
      elsif V.Kind = Object_Value and then H.Objects (Oid (V)).Class = Iterator_Object then
         It := Oid (V);
      elsif V.Kind = Object_Value then
         --  The protocol: o[Symbol.iterator] ( ), and its next.
         declare
            F, I, N : Value;
         begin
            Get (V, A_Iterator, F);
            if Pending then
               return;
            end if;
            if not Is_Callable (F) then
               Throw_Type ("object is not iterable (cannot read property Symbol(Symbol.iterator))");
               return;
            end if;
            Call_Value (F, V, No_Args, I);
            if Pending then
               return;
            end if;
            if I.Kind /= Object_Value then
               Throw_Type ("Result of the Symbol.iterator method is not an object");
               return;
            end if;
            if H.Objects (Oid (I)).Class = Iterator_Object then
               It := Oid (I);
               return;
            end if;
            Get (I, A_Next, N);
            if Pending then
               return;
            end if;
            New_Object (H.all, Iterator_Object, Iterator_Proto, It);
            H.Objects (It).This_Value := I;
            H.Objects (It).Home := 3;
            H.Objects (It).Target := (if N.Kind = Object_Value then Oid (N) else 0);
         end;
      else
         Throw_Type (Atom_Text (Type_Name (V)) & " is not iterable");
      end if;
   end Make_Iterator;

   --  Element K of the array O; one with attributes or a getter is a
   --  property. Empty: a hole.
   function Item_At (O : Object_Id; K : Natural) return Value is
      V : Value := Element (H.all, O, K);
   begin
      if V.Kind = Empty and then H.Objects (O).Index_Props then
         Get (Obj (O), Number_Atom (Num (Long_Float (K)).P), V);
      end if;
      return V;
   end Item_At;

   --  The iterator's next value; Done at the end.
   procedure Iterator_Step (It : Object_Id; V : out Value; Done : out Boolean) is
      Src : constant Value := H.Objects (It).This_Value;
      I   : constant Natural := H.Objects (It).Native;
   begin
      Done := False;
      if H.Objects (It).Home = 4 then
         Done := True;
         V := Undefined_Value;
      elsif H.Objects (It).Home = 3 then
         declare
            R, D : Value;
         begin
            V := Undefined_Value;
            if H.Objects (It).Target = 0 then
               Throw_Type ("iterator.next is not a function");
               Done := True;
               return;
            end if;
            Call_Value (Obj (H.Objects (It).Target), Src, No_Args, R);
            if Pending then
               Done := True;
               H.Objects (It).Home := 4;
               return;
            end if;
            if R.Kind /= Object_Value then
               Throw_Type ("Iterator result " & Atom_Text (Type_Name (R)) & " is not an object");
               Done := True;
               H.Objects (It).Home := 4;
               return;
            end if;
            Get (R, A_Done, D);
            if not Pending and then To_Boolean (D) then
               Done := True;
               H.Objects (It).Home := 4;
               return;
            end if;
            Get (R, A_Value, V);
            Done := Pending;
         end;
      elsif H.Objects (It).Home >= 10 then
         --  A Map's or Set's entries, from I on (deleted ones skipped).
         declare
            M    : constant Object_Id := Oid (Src);
            Keys : constant Object_Id := H.Objects (M).Target;
            J    : Natural := I;
         begin
            while J < H.Objects (Keys).Length and then Element (H.all, Keys, J).Kind = Empty loop
               J := J + 1;
            end loop;
            if J >= H.Objects (Keys).Length then
               Done := True;
               V := Undefined_Value;
               H.Objects (It).Home := 4;
               return;
            end if;
            H.Objects (It).Native := J + 1;
            declare
               K  : constant Value := Element (H.all, Keys, J);
               KV : constant Value :=
                 (if H.Objects (M).Home /= 0 then Element (H.all, H.Objects (M).Home, J) else K);
               E  : Object_Id;
            begin
               case H.Objects (It).Home is
                  when 10 => V := K;
                  when 11 => V := KV;
                  when others =>
                     New_Array (0, E);
                     Push (E, K);
                     Push (E, KV);
                     V := Obj (E);
               end case;
            end;
         end;
      elsif Src.Kind = String_Value then
         declare
            S : constant String_Id := Sid (Src);
            L : constant Natural := Length (H.all, S);
         begin
            if I >= L then
               Done := True;
               V := Undefined_Value;
               return;
            end if;
            declare
               C : constant Code_Unit := Unit (H.all, S, I + 1);
            begin
               if C in 16#D800# .. 16#DBFF# and then I + 1 < L and then Unit (H.all, S, I + 2) in 16#DC00# .. 16#DFFF#
               then
                  V := New_Units ([C, Unit (H.all, S, I + 2)]);
                  H.Objects (It).Native := I + 2;
               else
                  V := New_Units ([1 => C]);
                  H.Objects (It).Native := I + 1;
               end if;
            end;
         end;
      elsif Src.Kind = Object_Value then
         declare
            A    : constant Object_Id := Oid (Src);
            Kind : constant Natural := H.Objects (It).Home;   --  0 values, 1 keys, 2 entries
         begin
            if I >= H.Objects (A).Length then
               Done := True;
               V := Undefined_Value;
               H.Objects (It).This_Value := Undefined_Value;
               return;
            end if;
            H.Objects (It).Native := I + 1;
            case Kind is
               when 1 =>
                  V := Int_Value (Long_Long_Integer (I));
               when 2 =>
                  declare
                     E : Object_Id;
                     X : Value := Item_At (A, I);
                  begin
                     if X.Kind = Empty then
                        X := Undefined_Value;
                     end if;
                     New_Array (0, E);
                     Push (E, Int_Value (Long_Long_Integer (I)));
                     Push (E, X);
                     V := Obj (E);
                  end;
               when others =>
                  V := Item_At (A, I);
                  if V.Kind = Empty then
                     V := Undefined_Value;
                  end if;
            end case;
         end;
      else
         Done := True;
         V := Undefined_Value;
      end if;
   end Iterator_Step;

   ------------------------------------------------------------------------
   --  Calls
   ------------------------------------------------------------------------

   procedure Too_Deep is
   begin
      Throw_Range ("Maximum call stack size exceeded");
   end Too_Deep;

   --  How far down the machine's stack calls may nest (Set_Stack_Floor).
   --  Past it is left for what the last call needs itself.
   Stack_Floor : System.Storage_Elements.Integer_Address := 0;

   function Frame_Address (Level : Interfaces.Unsigned_32) return System.Address
   with Import, Convention => Intrinsic, External_Name => "__builtin_frame_address";

   --  Whether calls have used up the machine's stack: script that calls
   --  itself through built-ins (a toString that reads itself as text).
   function Stack_Spent return Boolean is
     (System.Storage_Elements."<" (System.Storage_Elements.To_Integer (Frame_Address (0)), Stack_Floor))
   with Inline_Always;

   --  The call whose callee is at F_At, this at F_At + 1 and Argc
   --  arguments after: a script function gets a new frame (Entered) and
   --  runs from the dispatch loop; a native runs now, its result at F_At.
   procedure Make_Coroutine (G : out Natural);
   procedure New_Promise (P : out Object_Id; Proto : Object_Id := 0);
   procedure Async_Step (G : Natural; Sent : Value; Is_Throw : Boolean);

   --  A primitive as an object (7.1.18 ToObject); null and undefined stay.
   function Boxed (V : Value) return Value is
      O : Object_Id;
   begin
      if V.Kind in Object_Value | Undefined | Null_Kind | Empty then
         return V;
      end if;
      New_Object (H.all,
                  (case V.Kind is
                      when String_Value => String_Object, when Number_Value => Number_Object,
                      when Symbol_Value => Symbol_Object, when BigInt_Value => BigInt_Object,
                      when others => Boolean_Object),
                  (case V.Kind is
                      when String_Value => String_Proto, when Number_Value => Number_Proto,
                      when Symbol_Value => Symbol_Proto, when BigInt_Value => BigInt_Proto,
                      when others => Boolean_Proto), O);
      if O = 0 then
         return V;
      end if;
      H.Objects (O).This_Value := V;
      return Obj (O);
   end Boxed;

   procedure Start_Call (F_At : Natural; Argc : Natural; Construct : Boolean; New_Target : Value;
                         Entered : out Boolean) is
      F : constant Value := Stack (F_At);
   begin
      Entered := False;
      if not Is_Callable (F) then
         Throw_Type ((if F.Kind = Object_Value then "object" else Atom_Text (Type_Name (F))) & " is not a function");
         Sp := F_At;
         return;
      elsif Stack_Spent then
         Sp := F_At;
         Too_Deep;
         return;
      end if;
      declare
         O : constant Object_Id := Oid (F);
         X : Object renames H.Objects (O);
      begin
         case X.Class is
            when Script_Function =>
               declare
                  Info : Function_Info renames Pg.Funcs (X.Code);
                  B    : constant Natural := F_At + 2;
                  N    : Natural := Argc;
                  This : Value := Stack (F_At + 1);
               begin
                  if X.Is_Class and then not Construct then
                     Throw_Type ("Class constructor " & Atom_Text (Info.Name) & " cannot be invoked without 'new'");
                     Sp := F_At;
                     return;
                  end if;
                  if Fr >= Max_Frames or else B + Info.Registers + 64 > Max_Stack then
                     Sp := F_At;
                     Too_Deep;
                     return;
                  end if;
                  if X.Is_Arrow then
                     This := X.This_Value;
                  elsif not Info.Is_Strict and then This.Kind in Undefined | Null_Kind | Empty then
                     This := Obj (Global);
                  elsif not Info.Is_Strict then
                     This := Boxed (This);
                  end if;
                  Fr := Fr + 1;
                  Frames (Fr) := (Func => X.Code, Ret_PC => PC, Base => B, Result_At => F_At, Callee => O,
                                  This => This, Caller_Ctx => Ctx, Args => 0, New_Target => New_Target,
                                  Construct => Construct, Gen => 0);
                  if Info.Uses_Arguments then
                     declare
                        A : Object_Id;
                     begin
                        New_Object (H.all, Arguments_Object, Object_Proto, A);
                        for K in 0 .. Argc - 1 loop
                           Set_Element (H.all, A, K, Stack (B + K));
                        end loop;
                        Frames (Fr).Args := A;
                     end;
                  end if;
                  if Info.Has_Rest then
                     declare
                        A : Object_Id;
                        P : constant Natural := Info.Params - 1;
                     begin
                        for K in Argc .. P - 1 loop
                           Stack (B + K) := Undefined_Value;
                        end loop;
                        New_Array (0, A);
                        for K in P .. Argc - 1 loop
                           Push (A, Stack (B + K));
                        end loop;
                        Stack (B + P) := Obj (A);
                        N := Info.Params;
                     end;
                  elsif N > Info.Params then
                     N := Info.Params;
                  end if;
                  for K in N .. Info.Registers - 1 loop
                     Stack (B + K) := Undefined_Value;
                  end loop;
                  Base := B;
                  Sp := B + Info.Registers - 1;
                  Ctx := X.Context;
                  if Info.Ctx_Slots > 0 then
                     declare
                        C : Context_Id;
                     begin
                        New_Context (H.all, Ctx, Info.Ctx_Slots, C);
                        if C = 0 then
                           Out_Of_Memory;
                           return;
                        end if;
                        Ctx := C;
                     end;
                  end if;
                  PC := Info.First;
                  Entered := True;
                  if Info.Is_Generator or else Info.Is_Async then
                     declare
                        G : Natural;
                     begin
                        Make_Coroutine (G);
                        Entered := False;
                        if G = 0 then
                           return;
                        end if;
                        if Info.Is_Generator then
                           declare
                              PV : Value;
                              GO : Object_Id;
                           begin
                              Get (F, A_Prototype, PV);
                              Pending := False;
                              New_Object (H.all, Generator_Object,
                                          (if PV.Kind = Object_Value then Oid (PV) else Generator_Proto), GO);
                              H.Objects (GO).Native := G;
                              Gens (G).Obj := GO;
                              Stack (F_At) := Obj (GO);
                           end;
                        else
                           declare
                              P : Object_Id;
                           begin
                              New_Promise (P);
                              Gens (G).Promise := P;
                              Async_Step (G, Undefined_Value, False);
                              Stack (F_At) := Obj (P);
                           end;
                        end if;
                        Sp := F_At;
                     end;
                  end if;
               end;
            when Native_Function =>
               --  f.call (this, a1 ..) and f.apply (this, [a1 ..]): the values
               --  are moved into place and f called from here, so it runs in
               --  the same dispatch loop.
               if X.Native = Native_Id'Pos (N_Function_Call) and then not Construct
                 and then Is_Callable (Stack (F_At + 1))
               then
                  Stack (F_At) := Stack (F_At + 1);
                  for K in 1 .. Argc loop
                     Stack (F_At + K) := Stack (F_At + K + 1);
                  end loop;
                  if Argc = 0 then
                     Stack (F_At + 1) := Undefined_Value;
                  end if;
                  Sp := F_At + 1 + Natural'Max (Argc, 1) - 1;
                  Start_Call (F_At, Natural'Max (Argc, 1) - 1, False, Undefined_Value, Entered);
                  return;
               elsif X.Native = Native_Id'Pos (N_Function_Apply) and then not Construct and then Argc >= 2
                 and then Is_Callable (Stack (F_At + 1)) and then Stack (F_At + 3).Kind = Object_Value
                 and then H.Objects (Oid (Stack (F_At + 3))).Class = Array_Object
                 and then not H.Objects (Oid (Stack (F_At + 3))).Index_Props
                 and then H.Objects (Oid (Stack (F_At + 3))).Proto = Array_Proto
                 and then H.Objects (Oid (Stack (F_At + 3))).Length < Max_Stack - F_At - 66
               then
                  declare
                     A : constant Object_Id := Oid (Stack (F_At + 3));
                     N : constant Natural := H.Objects (A).Length;
                  begin
                     Stack (F_At) := Stack (F_At + 1);
                     Stack (F_At + 1) := Stack (F_At + 2);
                     for K in 0 .. N - 1 loop
                        Stack (F_At + 2 + K) := Element (H.all, A, K);
                        if Stack (F_At + 2 + K).Kind = Empty then
                           Stack (F_At + 2 + K) := Undefined_Value;
                        end if;
                     end loop;
                     Sp := F_At + 1 + N;
                     Start_Call (F_At, N, False, Undefined_Value, Entered);
                  end;
                  return;
               end if;
               declare
                  R : Value;
               begin
                  Sp := F_At + 1 + Argc;
                  Native_New_Target := (if Construct then New_Target else Undefined_Value);
                  Call_Native (Native_Id'Val (X.Native), Stack (F_At + 1), F_At + 2, Argc, Construct, R);
                  Sp := F_At;
                  Stack (Sp) := R;
               end;
            when Bound_Function =>
               declare
                  Extra : constant Natural := X.Length;
               begin
                  if F_At + 2 + Argc + Extra + 64 > Max_Stack then
                     Too_Deep;
                     Sp := F_At;
                     return;
                  end if;
                  for K in reverse 0 .. Argc - 1 loop
                     Stack (F_At + 2 + Extra + K) := Stack (F_At + 2 + K);
                  end loop;
                  for K in 0 .. Extra - 1 loop
                     Stack (F_At + 2 + K) := Element (H.all, O, K);
                  end loop;
                  Stack (F_At) := Obj (X.Target);
                  if not Construct then
                     Stack (F_At + 1) := X.This_Value;
                  end if;
                  Sp := F_At + 1 + Argc + Extra;
                  Start_Call (F_At, Argc + Extra, Construct,
                              (if Construct and then New_Target = F then Obj (X.Target) else New_Target), Entered);
               end;
            when others =>
               null;
         end case;
      end;
   end Start_Call;

   --  [f a1 .. an] at F_At: make this (for a script constructor) and call.
   procedure Execute (Entry_Fr : Natural; Floor0 : Integer := -1);

   procedure Start_Construct (F_At : Natural; Argc : Natural; Entered : out Boolean;
                              New_Target : Value := Empty_Value)
   is
      F  : constant Value := Stack (F_At);
      NT : constant Value := (if New_Target.Kind = Empty then F else New_Target);
   begin
      Entered := False;
      if not Is_Callable (F)
        or else (H.Objects (Oid (F)).Class = Script_Function
                 and then (H.Objects (Oid (F)).Is_Arrow or else Pg.Funcs (H.Objects (Oid (F)).Code).Is_Method))
      then
         Throw_Type ((if F.Kind = Object_Value then "object" else Atom_Text (Type_Name (F))) & " is not a constructor");
         Sp := F_At;
         return;
      end if;
      --  Make room for this.
      for K in reverse F_At + 1 .. F_At + Argc loop
         Stack (K + 1) := Stack (K);
      end loop;
      Sp := F_At + Argc + 1;
      declare
         Target : Value := F;
      begin
         while H.Objects (Oid (Target)).Class = Bound_Function loop
            Target := Obj (H.Objects (Oid (Target)).Target);
         end loop;
         if H.Objects (Oid (Target)).Class = Script_Function and then H.Objects (Oid (Target)).Derived then
            Stack (F_At + 1) := Empty_Value;   --  this comes from super ( )
         elsif H.Objects (Oid (Target)).Class = Script_Function then
            declare
               P    : Value;
               This : Object_Id;
               Init : constant Object_Id := H.Objects (Oid (Target)).Target;
            begin
               Get (NT, A_Prototype, P);
               if Pending then
                  Sp := F_At;
                  return;
               end if;
               New_Object (H.all, Ordinary, (if P.Kind = Object_Value then Oid (P) else Object_Proto), This);
               Stack (F_At + 1) := Obj (This);
               if H.Objects (Oid (Target)).Is_Class and then Init /= 0 then
                  declare
                     Ignored : Value;
                  begin
                     Call_Value (Obj (Init), Obj (This), No_Args, Ignored);
                  end;
                  if Pending then
                     Sp := F_At;
                     return;
                  end if;
               end if;
            end;
         else
            Stack (F_At + 1) := Undefined_Value;
         end if;
      end;
      Start_Call (F_At, Argc, True, NT, Entered);
   end Start_Construct;

   procedure Construct_Value (F : Value; Args : Value_Array; New_Target : Value; R : out Value) is
      At_F    : constant Natural := Sp + 1;
      Entered : Boolean;
   begin
      R := Undefined_Value;
      if Pending then
         return;
      end if;
      if At_F + Args'Length + 64 > Max_Stack or else Stack_Spent then
         Too_Deep;
         return;
      end if;
      Stack (At_F) := F;
      for K in Args'Range loop
         Stack (At_F + K - Args'First + 1) := Args (K);
      end loop;
      Sp := At_F + Args'Length;
      Start_Construct (At_F, Args'Length, Entered, New_Target);
      if Entered then
         Execute (Fr);
      end if;
      if not Pending then
         R := Stack (At_F);
      end if;
      Sp := At_F - 1;
   end Construct_Value;

   function Catch (Entry_Fr : Natural; Floor : Natural) return Boolean;

   ------------------------------------------------------------------------
   --  Coroutines: a generator's or async function's frame, kept off the
   --  stack while it is suspended (its registers, operands and handlers).
   ------------------------------------------------------------------------

   procedure Save_Segment (G : Natural) is
      Len : constant Natural := (if Sp >= Base then Sp - Base + 1 else 0);
   begin
      if Len > Gens (G).Cap then
         declare
            First : Slot_Index;
         begin
            Reserve_Slots (H.all, 2 * Len, First);
            if First = 0 then
               Out_Of_Memory;
               return;
            end if;
            Gens (G).Saved := First;
            Gens (G).Cap := 2 * Len;
         end;
      end if;
      for K in 0 .. Len - 1 loop
         H.Slots (Gens (G).Saved + K) := Stack (Base + K);
      end loop;
      Gens (G).Len := Len;
   end Save_Segment;

   procedure Free_Coroutine (G : Natural) is
   begin
      Gens (G).State := Gen_Done;
      Gens (G).Obj := 0;
      if Gen_Free_Top < Max_Gens then
         Gen_Free_Top := Gen_Free_Top + 1;
         Gen_Free (Gen_Free_Top) := G;
      end if;
   end Free_Coroutine;

   --  The frame just entered, as a coroutine at its start; the frame is
   --  left (Sp back at its callee).
   procedure Make_Coroutine (G : out Natural) is
      F : constant Frame := Frames (Fr);
   begin
      if Gen_Free_Top > 0 then
         G := Gen_Free (Gen_Free_Top);
         Gen_Free_Top := Gen_Free_Top - 1;
      elsif Gen_Count < Max_Gens then
         Gen_Count := Gen_Count + 1;
         if Gen_Count > Gen_Limit then
            H.Due := True;
         end if;
         G := Gen_Count;
         Gens (G) := (others => <>);
      else
         G := 0;
      end if;
      if G /= 0 then
         Gens (G).State := Gen_Start;
         Gens (G).Func := F.Func;
         Gens (G).PC := PC;
         Gens (G).Ctx := Ctx;
         Gens (G).Callee := F.Callee;
         Gens (G).This := F.This;
         Gens (G).Args := F.Args;
         Gens (G).New_Target := F.New_Target;
         Gens (G).NH := 0;
         Gens (G).Promise := 0;
         Gens (G).Obj := 0;
         Save_Segment (G);
      end if;
      Ctx := F.Caller_Ctx;
      PC := F.Ret_PC;
      Sp := F.Result_At;
      Fr := Fr - 1;
      Base := Frames (Fr).Base;
      if G = 0 then
         Too_Deep;
      end if;
   end Make_Coroutine;

   type Outcome_Kind is (Yielded, Returned, Threw);

   --  Run the coroutine G from where it stopped: Sent is the value of the
   --  yield or await it stopped at (thrown there, with Is_Throw).
   procedure Resume (G : Natural; Sent : Value; Is_Throw : Boolean; Out_K : out Outcome_Kind; V : out Value) is
      Start : constant Boolean := Gens (G).State = Gen_Start;
      F_At  : constant Natural := Sp + 1;
      B     : constant Natural := F_At + 2;
      Entry_Fr : Natural;
      Floor : Natural;
   begin
      V := Undefined_Value;
      Out_K := Threw;
      if Fr >= Max_Frames or else B + Gens (G).Len + 64 > Max_Stack then
         Too_Deep;
         return;
      end if;
      Stack (F_At) := Obj (Gens (G).Callee);
      Stack (F_At + 1) := Gens (G).This;
      for K in 0 .. Gens (G).Len - 1 loop
         Stack (B + K) := H.Slots (Gens (G).Saved + K);
      end loop;
      Sp := B + Gens (G).Len - 1;
      Fr := Fr + 1;
      Entry_Fr := Fr;
      Frames (Fr) := (Func => Gens (G).Func, Ret_PC => PC, Base => B, Result_At => F_At, Callee => Gens (G).Callee,
                      This => Gens (G).This, Caller_Ctx => Ctx, Args => Gens (G).Args,
                      New_Target => Gens (G).New_Target, Construct => False, Gen => G);
      Floor := Handler_Top;
      for K in reverse 1 .. Gens (G).NH loop
         Handler_Top := Handler_Top + 1;
         Handlers (Handler_Top) := (Fr => Fr, PC => Gens (G).Hs (K).PC, Sp => B + Gens (G).Hs (K).Rel_Sp,
                                    Ctx => Gens (G).Hs (K).Ctx);
      end loop;
      Base := B;
      Ctx := Gens (G).Ctx;
      PC := Gens (G).PC;
      Gens (G).State := Gen_Running;
      Suspended := False;
      if not Start then
         Sp := Sp + 1;
         Stack (Sp) := Sent;
      end if;
      if Is_Throw then
         Throw_Value (Sent);
         if not Catch (Entry_Fr, Floor) then
            Gens (G).State := Gen_Done;
            Sp := F_At - 1;
            return;
         end if;
      end if;
      Execute (Entry_Fr, Floor);
      if Pending or else Fatal then
         Gens (G).State := Gen_Done;
      elsif Suspended then
         Out_K := Yielded;
         V := Stack (F_At);
      else
         Gens (G).State := Gen_Done;
         Out_K := Returned;
         V := Stack (F_At);
      end if;
      Suspended := False;
      Sp := F_At - 1;
   end Resume;

   ------------------------------------------------------------------------
   --  Promises (27.2) and the job queue
   ------------------------------------------------------------------------

   procedure New_Promise (P : out Object_Id; Proto : Object_Id := 0) is
      R : Object_Id;
   begin
      New_Object (H.all, Promise_Object, (if Proto = 0 then Promise_Proto else Proto), P);
      New_Array (0, R);
      H.Objects (P).Target := R;
      H.Objects (P).Native := 0;
      H.Objects (P).Home := 0;
      H.Objects (P).This_Value := Undefined_Value;
   end New_Promise;

   procedure Enqueue (J : Job) is
   begin
      if Job_Tail = Max_Jobs then
         if Job_Head > 1 then
            --  Slide the live jobs down.
            for K in Job_Head .. Job_Tail loop
               Jobs (K - Job_Head + 1) := Jobs (K);
            end loop;
            Job_Tail := Job_Tail - Job_Head + 1;
            Job_Head := 1;
         else
            Out_Of_Memory;
            return;
         end if;
      end if;
      Job_Tail := Job_Tail + 1;
      Jobs (Job_Tail) := J;
   end Enqueue;

   procedure Trigger (P : Object_Id) is
      R : constant Object_Id := H.Objects (P).Target;
      Rejected : constant Boolean := H.Objects (P).Native = 2;
      Fresh : Object_Id;
   begin
      for K in 0 .. H.Objects (R).Length - 1 loop
         declare
            E : constant Object_Id := Oid (Element (H.all, R, K));
         begin
            Enqueue ((Kind => Reaction_Job, A => Element (H.all, E, (if Rejected then 1 else 0)),
                      B => H.Objects (P).This_Value, C => Element (H.all, E, 2), Flag => Rejected));
         end;
      end loop;
      New_Array (0, Fresh);
      H.Objects (P).Target := Fresh;
   end Trigger;

   procedure Fulfill (P : Object_Id; V : Value) is
   begin
      if H.Objects (P).Native /= 0 then
         return;
      end if;
      H.Objects (P).Native := 1;
      H.Objects (P).This_Value := V;
      Trigger (P);
   end Fulfill;

   procedure Reject_Promise (P : Object_Id; E : Value) is
   begin
      if H.Objects (P).Native /= 0 then
         return;
      end if;
      H.Objects (P).Native := 2;
      H.Objects (P).This_Value := E;
      if H.Objects (P).Home = 0 and then Unhandled_Count < Max_Unhandled then
         Unhandled_Count := Unhandled_Count + 1;
         Unhandled (Unhandled_Count) := P;
      end if;
      Trigger (P);
   end Reject_Promise;

   procedure Resolve_Promise (P : Object_Id; X : Value) is
      T : Value;
   begin
      if H.Objects (P).Native /= 0 then
         return;
      end if;
      if X.Kind = Object_Value and then Oid (X) = P then
         Reject_Promise (P, Make_Error (Type_Error_Proto, "Chaining cycle detected for promise #<Promise>"));
         return;
      end if;
      if X.Kind /= Object_Value then
         Fulfill (P, X);
         return;
      end if;
      Get (X, A_Then, T);
      if Pending then
         declare
            E : constant Value := Exc;
         begin
            Pending := False;
            Reject_Promise (P, E);
         end;
         return;
      end if;
      if not Is_Callable (T) then
         Fulfill (P, X);
         return;
      end if;
      Enqueue ((Kind => Thenable_Job, A => Obj (P), B => X, C => T, Flag => False));
   end Resolve_Promise;

   procedure Perform_Then (P : Object_Id; On_F, On_R : Value; Derived : Value) is
      E : Object_Id;
   begin
      H.Objects (P).Home := 1;   --  handled
      case H.Objects (P).Native is
         when 0 =>
            New_Array (0, E);
            Push (E, On_F);
            Push (E, On_R);
            Push (E, Derived);
            Push (H.Objects (P).Target, Obj (E));
         when 1 =>
            Enqueue ((Kind => Reaction_Job, A => On_F, B => H.Objects (P).This_Value, C => Derived, Flag => False));
         when others =>
            Enqueue ((Kind => Reaction_Job, A => On_R, B => H.Objects (P).This_Value, C => Derived, Flag => True));
      end case;
   end Perform_Then;

   --  A native function of kind Id for promise machinery.
   function Helper (Id : Native_Id; Target : Object_Id; Home : Object_Id := 0; Len : Natural := 1)
     return Object_Id
   is
      F : Object_Id;
   begin
      New_Object (H.all, Native_Function, Function_Proto, F);
      H.Objects (F).Native := Native_Id'Pos (Id);
      H.Objects (F).Code := A_Empty;
      H.Objects (F).Target := Target;
      H.Objects (F).Home := Home;
      H.Objects (F).Length := Len;
      return F;
   end Helper;

   --  P's resolve and reject functions (once, between them).
   procedure Make_Resolvers (P : Object_Id; Res, Rej : out Object_Id) is
      Flag : Object_Id;
   begin
      New_Object (H.all, Ordinary, 0, Flag);
      H.Objects (Flag).Native := 0;
      Res := Helper (N_Resolve_Fn, P, Flag);
      Rej := Helper (N_Reject_Fn, P, Flag);
   end Make_Resolvers;

   --  PromiseResolve (%Promise%, V).
   function To_Promise (V : Value) return Object_Id is
      P : Object_Id;
   begin
      if V.Kind = Object_Value and then H.Objects (Oid (V)).Class = Promise_Object then
         return Oid (V);
      end if;
      New_Promise (P);
      Resolve_Promise (P, V);
      return P;
   end To_Promise;

   --  One step of an async function: run it to its next await (then wait
   --  for that), or to its end (then settle its promise).
   procedure Async_Step (G : Natural; Sent : Value; Is_Throw : Boolean) is
      P : constant Object_Id := Gens (G).Promise;
      K : Outcome_Kind;
      V : Value;
   begin
      Resume (G, Sent, Is_Throw, K, V);
      case K is
         when Threw =>
            Free_Coroutine (G);
            if Fatal then
               return;
            end if;
            declare
               E : constant Value := Exc;
            begin
               Pending := False;
               Reject_Promise (P, E);
            end;
         when Returned =>
            Free_Coroutine (G);
            Resolve_Promise (P, V);
         when Yielded =>
            declare
               --  These first: they hold G while To_Promise runs a getter.
               F : constant Object_Id := Helper (N_Async_Ful, 0);
               R : constant Object_Id := Helper (N_Async_Rej, 0);
               Q : Object_Id;
            begin
               H.Objects (F).This_Value := Int_Value (Long_Long_Integer (G));
               H.Objects (R).This_Value := Int_Value (Long_Long_Integer (G));
               Q := To_Promise (V);
               Perform_Then (Q, Obj (F), Obj (R), Undefined_Value);
            end;
      end case;
   end Async_Step;

   procedure Run_Job (J : Job) is
      R : Value;
   begin
      case J.Kind is
         when Reaction_Job =>
            if Is_Callable (J.A) then
               Call_Value (J.A, Undefined_Value, [1 => J.B], R);
               if Fatal then
                  return;
               end if;
               if Pending then
                  declare
                     E : constant Value := Exc;
                  begin
                     Pending := False;
                     if J.C.Kind = Object_Value then
                        Reject_Promise (Oid (J.C), E);
                     end if;
                  end;
               elsif J.C.Kind = Object_Value then
                  Resolve_Promise (Oid (J.C), R);
               end if;
            elsif J.C.Kind = Object_Value then
               if J.Flag then
                  Reject_Promise (Oid (J.C), J.B);
               else
                  Resolve_Promise (Oid (J.C), J.B);
               end if;
            end if;
         when Thenable_Job =>
            declare
               Res, Rej : Object_Id;
            begin
               Make_Resolvers (Oid (J.A), Res, Rej);
               Call_Value (J.C, J.B, [Obj (Res), Obj (Rej)], R);
               if Pending and then not Fatal then
                  declare
                     E : constant Value := Exc;
                  begin
                     Pending := False;
                     if H.Objects (H.Objects (Res).Home).Native = 0 then
                        H.Objects (H.Objects (Res).Home).Native := 1;
                        Reject_Promise (Oid (J.A), E);
                     end if;
                  end;
               end if;
            end;
         when Call_Job =>
            Call_Value (J.A, Undefined_Value, No_Args, R);   --  an error here is uncaught
      end case;
   end Run_Job;

   procedure Drain_Jobs is
   begin
      while Job_Head <= Job_Tail and then not Fatal and then not Pending loop
         declare
            J : constant Job := Jobs (Job_Head);
         begin
            Job_Head := Job_Head + 1;
            Run_Job (J);
         end;
      end loop;
      if Job_Head > Job_Tail then
         Job_Head := 1;
         Job_Tail := 0;
      end if;
   end Drain_Jobs;

   --  The jobs, then each timer in turn (on a virtual clock), until
   --  nothing is left that keeps the program alive.
   procedure Run_Event_Loop (Until_Settled : Object_Id := 0) is
      Fired : Natural := 0;
   begin
      loop
         Drain_Jobs;
         exit when Pending or else Fatal;
         exit when Until_Settled /= 0 and then H.Objects (Until_Settled).Native /= 0;
         declare
            Best  : Natural := 0;
            Alive : Boolean := False;
         begin
            for K in 1 .. Timer_Count loop
               if Timers (K).Live then
                  Alive := Alive or else Timers (K).Ref;
                  if Best = 0 or else Timers (K).Due < Timers (Best).Due
                    or else (Timers (K).Due = Timers (Best).Due and then Timers (K).Seq < Timers (Best).Seq)
                  then
                     Best := K;
                  end if;
               end if;
            end loop;
            exit when Best = 0 or else not Alive;
            Fired := Fired + 1;
            exit when Fired > 10_000_000;
            declare
               T : constant Timer := Timers (Best);
               R : Value;
               Args : Value_Array (1 .. (if T.Args = 0 then 0 else H.Objects (T.Args).Length));
            begin
               if T.Due > Virtual_Now then
                  Virtual_Now := T.Due;
               end if;
               if T.Repeat then
                  Timer_Seq := Timer_Seq + 1;
                  Timers (Best).Due := Virtual_Now + T.Interval;
                  Timers (Best).Seq := Timer_Seq;
               else
                  Timers (Best).Live := False;
               end if;
               for K in Args'Range loop
                  Args (K) := Element (H.all, T.Args, K - 1);
               end loop;
               Call_Value (T.Fn, Undefined_Value, Args, R);
            end;
         end;
      end loop;
   end Run_Event_Loop;


   procedure Call_Value (F : Value; This : Value; Args : Value_Array; R : out Value) is
      At_F    : constant Natural := Sp + 1;
      Entered : Boolean;
   begin
      R := Undefined_Value;
      if Pending then
         return;
      end if;
      if At_F + Args'Length + 64 > Max_Stack or else Stack_Spent then
         Too_Deep;
         return;
      end if;
      Stack (At_F) := F;
      Stack (At_F + 1) := This;
      for K in Args'Range loop
         Stack (At_F + 1 + K - Args'First + 1) := Args (K);
      end loop;
      Sp := At_F + 1 + Args'Length;
      Start_Call (At_F, Args'Length, False, Undefined_Value, Entered);
      if Entered then
         Execute (Fr);
      end if;
      if not Pending then
         R := Stack (At_F);
      end if;
      Sp := At_F - 1;
   end Call_Value;

   ------------------------------------------------------------------------
   --  The dispatch loop
   ------------------------------------------------------------------------

   --  Catch the pending exception: the innermost handler of this
   --  Execute's frames, or none (then the frames are left).
   function Catch (Entry_Fr : Natural; Floor : Natural) return Boolean is
   begin
      if not Fatal and then Handler_Top > Floor and then Handlers (Handler_Top).Fr >= Entry_Fr then
         declare
            Hd : constant Handler := Handlers (Handler_Top);
         begin
            Handler_Top := Handler_Top - 1;
            Fr := Hd.Fr;
            Base := Frames (Fr).Base;
            Sp := Hd.Sp;
            Ctx := Hd.Ctx;
            PC := Hd.PC;
            Caught := Exc;
            Pending := False;
            return True;
         end;
      end if;
      Handler_Top := Floor;
      Ctx := Frames (Entry_Fr).Caller_Ctx;
      PC := Frames (Entry_Fr).Ret_PC;
      Sp := Frames (Entry_Fr).Result_At;
      Fr := Entry_Fr - 1;
      Base := Frames (Fr).Base;
      return False;
   end Catch;

   --  One instruction, the general way (every op; the loop below does the
   --  common cases itself). PC is already past I.
   --  ns.Name, an enumerable live getter G.
   procedure Export_Getter (NS : Object_Id; Name : Atom; G : Object_Id) is
      Pair : Object_Id;
   begin
      New_Object (H.all, Accessor_Pair, 0, Pair);
      H.Objects (Pair).Target := G;
      Add_Own (H.all, NS, Name, Obj (Pair), Enumerable => True, Configurable => False, Accessor => True);
   end Export_Getter;

   --  ns.Name reads M.There, live.
   procedure Export_Via (NS : Object_Id; Name : Atom; M : Object_Id; There : Atom) is
      G : Object_Id;
   begin
      New_Object (H.all, Native_Function, Function_Proto, G);
      H.Objects (G).Native := Native_Id'Pos (N_Export_Get);
      H.Objects (G).Code := Name;
      H.Objects (G).Target := M;
      H.Objects (G).This_Value := Str (There);
      Export_Getter (NS, Name, G);
   end Export_Via;

   --  A specifier's path: relative to the importing module's folder, or
   --  (node:x, a bare name) in the library folder.
   function Resolve_Path (Spec : String; From : Natural) return String is
      function Dir (P : String) return String is
      begin
         for K in reverse P'Range loop
            if P (K) = '/' then
               return P (P'First .. K - 1);
            end if;
         end loop;
         return ".";
      end Dir;

      --  Collapse . and .. segments.
      function Normal (P : String) return String is
         Out_S : String (1 .. P'Length) := [others => ' '];
         N     : Natural := 0;
         K     : Positive := P'First;
      begin
         while K <= P'Last loop
            declare
               J : Natural := K;
            begin
               while J <= P'Last and then P (J) /= '/' loop
                  J := J + 1;
               end loop;
               declare
                  Seg : constant String := P (K .. J - 1);
               begin
                  if Seg = "." or else (Seg'Length = 0 and then N > 0) then
                     null;
                  elsif Seg = ".." and then N > 0 and then Out_S (1 .. N) /= ".." then
                     while N > 0 and then Out_S (N) /= '/' loop
                        N := N - 1;
                     end loop;
                     if N > 0 then
                        N := N - 1;
                     end if;
                  else
                     if (N > 0 and then Out_S (N) /= '/') or else (K = P'First and then Seg'Length = 0) then
                        N := N + 1;
                        Out_S (N) := '/';
                     end if;
                     Out_S (N + 1 .. N + Seg'Length) := Seg;
                     N := N + Seg'Length;
                  end if;
               end;
               K := J + 1;
            end;
         end loop;
         return Out_S (1 .. N);
      end Normal;
   begin
      if Spec'Length > 0 and then (Spec (Spec'First) = '.' or else Spec (Spec'First) = '/') then
         if Spec (Spec'First) = '/' then
            return Normal (Spec);
         end if;
         return Normal ((if From = 0 then "." else Dir (Modules (From).Path.all)) & "/" & Spec);
      end if;
      declare
         Name : String := Spec;
      begin
         for C of Name loop
            if C = ':' then
               C := '/';
            end if;
         end loop;
         return Normal ((if Lib_Dir = null then "" else Lib_Dir.all) & "/" & Name & ".js");
      end;
   end Resolve_Path;

   function Module_Index (Path : String) return Natural is
   begin
      for K in 1 .. Module_Count loop
         if Modules (K).Path.all = Path then
            return K;
         end if;
      end loop;
      return 0;
   end Module_Index;

   function Find_Module (Spec : String; From : Natural) return Natural is
     (Module_Index (Resolve_Path (Spec, From)));

   --  Key is a property that objects of O's class have without a slot for it.
   function Is_Special (O : Object_Id; Key : Atom) return Boolean is
     (case H.Objects (O).Class is
         when Ordinary => False,
         when Array_Object | Arguments_Object | String_Object => Key = A_Length,
         when Script_Function | Native_Function | Bound_Function =>
           Key = A_Length or else Key = A_Name or else Key = A_Prototype,
         when others => False);

   --  The slot behind a module namespace's getter G, through re-exports
   --  (export from): 0 when it is not one of those. Neither the getters nor
   --  the slots change once the module is linked.
   function Binding_Slot (G : Object_Id) return Slot_Index is
      F : Object_Id := G;
   begin
      for Hop in 1 .. 64 loop
         if F = 0 or else H.Objects (F).Class /= Native_Function then
            return 0;
         elsif H.Objects (F).Native = Native_Id'Pos (N_Binding_Get) then
            return H.Contexts (H.Objects (F).Context).Slots + Natural (LF (H.Objects (F).This_Value));
         elsif H.Objects (F).Native /= Native_Id'Pos (N_Export_Get) then
            return 0;
         end if;
         declare
            Slot : Slot_Index;
            E    : Shape_Id;
         begin
            Find_Own (H.all, H.Objects (F).Target, Sid (H.Objects (F).This_Value), Slot, E);
            if Slot = 0 or else not H.Shapes (E).Accessor or else H.Shapes (E).Configurable
              or else H.Slots (Slot).Kind = Empty
            then
               return 0;
            end if;
            F := H.Objects (Oid (H.Slots (Slot))).Target;
         end;
      end loop;
      return 0;
   end Binding_Slot;

   --  Objects of shape S have no property Key. (One with a deleted Key has
   --  none either, but another object of its shape may.)
   function Lacks (S : Shape_Id; Key : Atom) return Boolean is
      E : Shape_Id;
   begin
      Find_Key (H.all, S, Key, E);
      return E = 0;
   end Lacks;

   --  V's property Key the general way, remembered in Cc when it is plain
   --  data: V's own, or along its prototype chain.
   procedure Get_Caching (V : Value; Key : Atom; Cc : in out Cache; R : out Value) is
      Slot : Slot_Index;
      E    : Shape_Id;
   begin
      if V.Kind = String_Value and then Key /= A_Length then
         Find_Own (H.all, String_Proto, Key, Slot, E);
         if Slot /= 0 and then not H.Shapes (E).Accessor and then H.Slots (Slot).Kind /= Empty
           and then Index_Of_String (Key) < 0
         then
            --  From here on a change of String.prototype moves the epoch.
            declare
               Ignored : Shape_Id;
            begin
               Root (H.all, String_Proto, Ignored);
            end;
            R := H.Slots (Slot);
            Cc := (Shape => 0, Place => In_String_Proto, Holder => String_Proto, Slot => H.Shapes (E).Slot,
                   Epoch => H.Proto_Epoch, others => <>);
         else
            Get (V, Key, R);
         end if;
         return;
      elsif V.Kind /= Object_Value then
         Get (V, Key, R);
         return;
      end if;
      declare
         O : constant Object_Id := Oid (V);
         X : Object renames H.Objects (O);
         P : Object_Id;
      begin
         Find_Own (H.all, O, Key, Slot, E);
         if Slot /= 0 then
            if not H.Shapes (E).Accessor and then H.Slots (Slot).Kind /= Empty then
               R := H.Slots (Slot);
               Cc := (Shape => X.Shape, Place => In_Own, Holder => 0, Slot => H.Shapes (E).Slot, others => <>);
               return;
            elsif H.Shapes (E).Accessor and then H.Slots (Slot).Kind /= Empty
              and then not H.Shapes (E).Configurable
            then
               declare
                  B : constant Slot_Index := Binding_Slot (H.Objects (Oid (H.Slots (Slot))).Target);
               begin
                  if B /= 0 and then H.Slots (B).Kind /= Empty then
                     R := H.Slots (B);
                     Cc := (Shape => X.Shape, Place => In_Binding, Holder => O, Slot => B, others => <>);
                     return;
                  end if;
               end;
            end if;
         elsif not Is_Special (O, Key) and then Lacks (X.Shape, Key) then
            --  A function's length, name and prototype are not cached even on
            --  an object that is none: one may have the same shape.
            P := (if Key = A_Length or else Key = A_Name or else Key = A_Prototype
                    or else Index_Of_String (Key) >= 0 then 0 else X.Proto);
            while P /= 0 and then not Is_Special (P, Key) loop
               Find_Own (H.all, P, Key, Slot, E);
               if Slot /= 0 then
                  if not H.Shapes (E).Accessor and then H.Slots (Slot).Kind /= Empty then
                     R := H.Slots (Slot);
                     Cc := (Shape => X.Shape, Place => In_Proto, Holder => P, Slot => H.Shapes (E).Slot,
                            Epoch => H.Proto_Epoch, others => <>);
                     return;
                  end if;
                  exit;
               end if;
               P := H.Objects (P).Proto;
            end loop;
         end if;
         Get_From (O, Key, V, R);
      end;
   end Get_Caching;

   --  Target.Key := V, and the cache filled when that only writes a slot, or
   --  only adds one.
   procedure Set_Caching (Target : Value; Key : Atom; V : Value; Strict : Boolean; Cc : in out Cache) is
   begin
      if Target.Kind = Object_Value and then H.Objects (Oid (Target)).Class in Ordinary | Script_Function then
         declare
            O    : constant Object_Id := Oid (Target);
            X    : Object renames H.Objects (O);
            Old  : constant Shape_Id := X.Shape;
            Slot : Slot_Index;
            E    : Shape_Id;
            P    : Object_Id;
         begin
            Find_Own (H.all, O, Key, Slot, E);
            if Slot /= 0 and then not H.Shapes (E).Accessor and then H.Shapes (E).Writable then
               H.Slots (Slot) := V;
               Cc.Shape := Old;
               Cc.Slot := H.Shapes (E).Slot;
               return;
            end if;
            Set (Target, Key, V, Strict);
            if Slot = 0 and then not Pending and then X.Class = Ordinary and then X.Shape /= Old
              and then H.Shapes (X.Shape).Parent = Old and then H.Shapes (X.Shape).Key = Key
              and then H.Shapes (X.Shape).Enumerable and then H.Shapes (X.Shape).Writable
              and then H.Shapes (X.Shape).Configurable and then not H.Shapes (X.Shape).Accessor
              and then Lacks (Old, Key)
            then
               P := X.Proto;
               while P /= 0 loop
                  Find_Own (H.all, P, Key, Slot, E);
                  if Slot /= 0 and then (H.Shapes (E).Accessor or else not H.Shapes (E).Writable) then
                     return;
                  end if;
                  P := H.Objects (P).Proto;
               end loop;
               Cc.Add_Shape := Old;
               Cc.Next := X.Shape;
               Cc.Epoch := H.Proto_Epoch;
            end if;
         end;
      else
         Set (Target, Key, V, Strict);
      end if;
   end Set_Caching;

   procedure Step (I : Instruction; Entry_Fr : Natural; Leave : out Boolean) is
   begin
      Leave := False;
      case I.Code is
         when Nop | Debugger =>
            null;
         when Load_Two_Locals | Put_Load_Local | Clear_Local | Load_Local_Number | Inc_Local | Load_Checked_Ctx =>
            null;   --  the loop below does these itself, always
         when Pop =>
            Sp := Sp - 1;
         when Dup =>
            Stack (Sp + 1) := Stack (Sp);
            Sp := Sp + 1;
         when Dup2 =>
            Stack (Sp + 1) := Stack (Sp - 1);
            Stack (Sp + 2) := Stack (Sp);
            Sp := Sp + 2;
         when Swap =>
            declare
               T : constant Value := Stack (Sp);
            begin
               Stack (Sp) := Stack (Sp - 1);
               Stack (Sp - 1) := T;
            end;
         when Rot3 =>
            declare
               T : constant Value := Stack (Sp);
            begin
               Stack (Sp) := Stack (Sp - 1);
               Stack (Sp - 1) := Stack (Sp - 2);
               Stack (Sp - 2) := T;
            end;
         when Rot4 =>
            declare
               T : constant Value := Stack (Sp);
            begin
               Stack (Sp) := Stack (Sp - 1);
               Stack (Sp - 1) := Stack (Sp - 2);
               Stack (Sp - 2) := Stack (Sp - 3);
               Stack (Sp - 3) := T;
            end;
         when Push_Undefined =>
            Sp := Sp + 1;
            Stack (Sp) := Undefined_Value;
         when Push_Null =>
            Sp := Sp + 1;
            Stack (Sp) := Null_Value;
         when Push_True =>
            Sp := Sp + 1;
            Stack (Sp) := True_Value;
         when Push_False =>
            Sp := Sp + 1;
            Stack (Sp) := False_Value;
         when Push_Empty =>
            Sp := Sp + 1;
            Stack (Sp) := Empty_Value;
         when Push_Number =>
            Sp := Sp + 1;
            Stack (Sp) := (Number_Value, Pg.Consts (I.A));
         when Push_String =>
            Sp := Sp + 1;
            Stack (Sp) := Str (I.A);

         when Load_Local =>
            Sp := Sp + 1;
            Stack (Sp) := Stack (Base + I.A);
         when Store_Local =>
            Stack (Base + I.A) := Stack (Sp);
         when Check_Local | Check_Ctx =>
            if Stack (Sp).Kind = Empty then
               Throw_Reference ("Cannot access '" & Atom_Text ((if I.Code = Check_Local then I.B else I.C))
                                & "' before initialization");
            end if;
         when Load_Ctx =>
            declare
               C : Context_Id := Ctx;
            begin
               for K in 1 .. I.A loop
                  C := H.Contexts (C).Parent;
               end loop;
               Sp := Sp + 1;
               Stack (Sp) := H.Slots (H.Contexts (C).Slots + I.B);
            end;
         when Store_Ctx =>
            declare
               C : Context_Id := Ctx;
            begin
               for K in 1 .. I.A loop
                  C := H.Contexts (C).Parent;
               end loop;
               H.Slots (H.Contexts (C).Slots + I.B) := Stack (Sp);
            end;
         when Load_Global | Typeof_Global =>
            declare
               Cc : Cache renames Caches (I.C);
               G  : Object renames H.Objects (Global);
               V  : Value;
            begin
               if Cc.Shape = G.Shape and then Cc.Shape /= 0 then
                  V := H.Slots (G.Slots + Cc.Slot);
               else
                  V := Empty_Value;
               end if;
               if V.Kind = Empty then
                  declare
                     Slot : Slot_Index;
                     E    : Shape_Id;
                  begin
                     Find_Own (H.all, Global, I.A, Slot, E);
                     if Slot /= 0 and then not H.Shapes (E).Accessor and then H.Slots (Slot).Kind /= Empty then
                        V := H.Slots (Slot);
                        Cc.Shape := G.Shape;
                        Cc.Slot := H.Shapes (E).Slot;
                     elsif Has_Property (Global, I.A) then
                        Get_From (Global, I.A, Obj (Global), V);
                     elsif I.Code = Typeof_Global then
                        V := Undefined_Value;
                     else
                        Throw_Reference (Atom_Text (I.A) & " is not defined");
                     end if;
                  end;
               end if;
               Sp := Sp + 1;
               Stack (Sp) := V;
            end;
         when Store_Global =>
            declare
               Cc : Cache renames Caches (I.C);
               G  : Object renames H.Objects (Global);
            begin
               if Cc.Shape = G.Shape and then Cc.Shape /= 0 and then H.Slots (G.Slots + Cc.Slot).Kind /= Empty
               then
                  H.Slots (G.Slots + Cc.Slot) := Stack (Sp);
               else
                  declare
                     Slot : Slot_Index;
                     E    : Shape_Id;
                  begin
                     Find_Own (H.all, Global, I.A, Slot, E);
                     if Slot /= 0 and then not H.Shapes (E).Accessor and then H.Shapes (E).Writable
                       and then H.Slots (Slot).Kind /= Empty
                     then
                        H.Slots (Slot) := Stack (Sp);
                        Cc.Shape := G.Shape;
                        Cc.Slot := H.Shapes (E).Slot;
                     elsif I.B = 1 and then not Has_Property (Global, I.A) then
                        Throw_Reference (Atom_Text (I.A) & " is not defined");
                     else
                        Set (Obj (Global), I.A, Stack (Sp), I.B = 1);
                     end if;
                  end;
               end if;
            end;
         when Declare_Global =>
            declare
               Slot : Slot_Index;
               E    : Shape_Id;
            begin
               Find_Own (H.all, Global, I.A, Slot, E);
               if Slot = 0 then
                  Add_Own (H.all, Global, I.A, Undefined_Value, Configurable => False);
               end if;
            end;
         when Push_Context =>
            declare
               C : Context_Id;
            begin
               New_Context (H.all, Ctx, I.A, C);
               if C = 0 then
                  Out_Of_Memory;
               else
                  Ctx := C;
               end if;
            end;
         when Pop_Context =>
            Ctx := H.Contexts (Ctx).Parent;
         when Copy_Context =>
            declare
               Old : constant Context_Id := Ctx;
               C   : Context_Id;
            begin
               New_Context (H.all, H.Contexts (Old).Parent, H.Contexts (Old).Count, C);
               if C = 0 then
                  Out_Of_Memory;
               else
                  for K in 0 .. H.Contexts (Old).Count - 1 loop
                     H.Slots (H.Contexts (C).Slots + K) := H.Slots (H.Contexts (Old).Slots + K);
                  end loop;
                  Ctx := C;
               end if;
            end;
         when Load_This =>
            if Frames (Fr).This.Kind = Empty then
               Throw_Reference (No_Super);
            end if;
            Sp := Sp + 1;
            Stack (Sp) := Frames (Fr).This;
         when Load_Callee =>
            Sp := Sp + 1;
            Stack (Sp) := Obj (Frames (Fr).Callee);
         when Load_New_Target =>
            Sp := Sp + 1;
            Stack (Sp) := Frames (Fr).New_Target;
         when Load_Arguments =>
            Sp := Sp + 1;
            Stack (Sp) := (if Frames (Fr).Args /= 0 then Obj (Frames (Fr).Args) else Undefined_Value);

         when New_Object =>
            declare
               O : Object_Id;
            begin
               New_Object (H.all, Ordinary, Object_Proto, O);
               Sp := Sp + 1;
               Stack (Sp) := Obj (O);
            end;
         when New_Array =>
            declare
               O : Object_Id;
            begin
               New_Array (I.A, O);
               if not Pending then
                  for K in 0 .. I.A - 1 loop
                     H.Slots (H.Objects (O).Elements + K) := Stack (Sp - I.A + 1 + K);
                  end loop;
               end if;
               Sp := Sp - I.A + 1;
               Stack (Sp) := Obj (O);
            end;
         when Array_Append =>
            Push (Oid (Stack (Sp - 1)), Stack (Sp));
            Sp := Sp - 1;
         when Array_Hole =>
            Set_Length (H.all, Oid (Stack (Sp)), H.Objects (Oid (Stack (Sp))).Length + 1);
         when Array_Spread =>
            declare
               A  : constant Object_Id := Oid (Stack (Sp - 1));
               It : Object_Id;
               V  : Value;
               Done : Boolean;
            begin
               Make_Iterator (Stack (Sp), It);
               if not Pending then
                  loop
                     Iterator_Step (It, V, Done);
                     exit when Done or else Pending;
                     Push (A, V);
                  end loop;
               end if;
               Sp := Sp - 1;
            end;
         when Get_Named | Get_Named_Keep =>
            declare
               R : Value;
            begin
               Get_Caching (Stack (Sp), I.A, Caches (I.C), R);
               if I.Code = Get_Named_Keep then
                  Sp := Sp + 1;
               end if;
               Stack (Sp) := R;
            end;
         when Set_Named =>
            declare
               V : constant Value := Stack (Sp);
            begin
               Set_Caching (Stack (Sp - 1), I.A, V, I.B = 1, Caches (I.C));
               Sp := Sp - 1;
               Stack (Sp) := V;
            end;
         when Get_Keyed | Get_Keyed_Keep =>
            declare
               V   : constant Value := Stack (Sp - 1);
               K   : constant Value := Stack (Sp);
               R   : Value := Empty_Value;
            begin
               if V.Kind = Object_Value and then K.Kind = Number_Value
                 and then H.Objects (Oid (V)).Class in Array_Object | Arguments_Object
               then
                  declare
                     X : constant Long_Float := LF (K);
                     O : Object renames H.Objects (Oid (V));
                  begin
                     if X >= 0.0 and then X < Long_Float (O.Length) and then X = Long_Float'Floor (X) then
                        R := H.Slots (O.Elements + Natural (X));
                     end if;
                  end;
               elsif V.Kind = String_Value and then K.Kind = Number_Value then
                  declare
                     X : constant Long_Float := LF (K);
                  begin
                     if X >= 0.0 and then X < Long_Float (Length (H.all, Sid (V)))
                       and then X = Long_Float'Floor (X)
                     then
                        R := Str (Unit_String (Unit (H.all, Sid (V), Natural (X) + 1)));
                     else
                        R := Undefined_Value;
                     end if;
                  end;
               end if;
               if R.Kind = Empty then
                  if V.Kind in Undefined | Null_Kind then
                     declare
                        S : String_Id;
                     begin
                        To_String (K, S);
                        Throw_Type ("Cannot read properties of "
                          & (if V.Kind = Null_Kind then "null" else "undefined")
                                    & " (reading '" & To_UTF8 (H.all, S) & "')");
                     end;
                  else
                     declare
                        A : Atom;
                     begin
                        To_Key (K, A);
                        if not Pending then
                           Get (V, A, R);
                        end if;
                     end;
                  end if;
               end if;
               if I.Code = Get_Keyed then
                  Sp := Sp - 1;
               end if;
               Stack (Sp) := R;
            end;
         when Set_Keyed =>
            declare
               Target : constant Value := Stack (Sp - 2);
               K      : constant Value := Stack (Sp - 1);
               V      : constant Value := Stack (Sp);
               Done   : Boolean := False;
            begin
               if Target.Kind = Object_Value and then K.Kind = Number_Value
                 and then H.Objects (Oid (Target)).Class = Array_Object
                 and then H.Objects (Oid (Target)).Extensible
                 and then not H.Objects (Oid (Target)).Index_Props
               then
                  declare
                     X : constant Long_Float := LF (K);
                     O : constant Object_Id := Oid (Target);
                  begin
                     if X >= 0.0 and then X = Long_Float'Floor (X) and then X <= Long_Float (H.Objects (O).Length)
                     then
                        if X < Long_Float (H.Objects (O).Length) then
                           H.Slots (H.Objects (O).Elements + Natural (X)) := V;
                        else
                           Push (O, V);
                        end if;
                        Done := True;
                     end if;
                  end;
               end if;
               if not Done then
                  declare
                     A : Atom;
                  begin
                     To_Key (K, A);
                     if not Pending then
                        Set (Target, A, V, I.B = 1);
                     end if;
                  end;
               end if;
               Sp := Sp - 2;
               Stack (Sp) := V;
            end;
         when Define_Named =>
            declare
               O   : constant Object_Id := Oid (Stack (Sp - 1));
               Old : constant Shape_Id := H.Objects (O).Shape;
            begin
               Put (O, I.A, Stack (Sp), Enumerable => I.B /= 1);
               if I.C /= 0 and then H.Objects (O).Shape /= Old and then H.Shapes (H.Objects (O).Shape).Parent = Old
                 and then Lacks (Old, I.A)
               then
                  Caches (I.C).Add_Shape := Old;
                  Caches (I.C).Next := H.Objects (O).Shape;
               end if;
               Sp := Sp - 1;
            end;
         when Define_Keyed =>
            declare
               A : Atom;
               O : constant Object_Id := Oid (Stack (Sp - 2));
            begin
               To_Key (Stack (Sp - 1), A);
               if not Pending then
                  Put (O, A, Stack (Sp), Enumerable => I.B /= 1);
               end if;
               Sp := Sp - 2;
            end;
         when Define_Getter | Define_Setter =>
            declare
               F    : constant Value := Stack (Sp);
               Key  : Atom := I.A;
               O    : Object_Id;
               Pair : Object_Id := 0;
               Slot : Slot_Index;
               E    : Shape_Id;
            begin
               if I.A = 0 then
                  To_Key (Stack (Sp - 1), Key);
                  Sp := Sp - 1;
               end if;
               O := Oid (Stack (Sp - 1));
               Find_Own (H.all, O, Key, Slot, E);
               if Slot /= 0 and then H.Shapes (E).Accessor then
                  Pair := Oid (H.Slots (Slot));
               else
                  New_Object (H.all, Accessor_Pair, 0, Pair);
                  if Slot /= 0 then                   --  in a data property's place
                     H.Slots (Slot) := Obj (Pair);
                     Set_Attributes (H.all, O, Key, Enumerable => I.B /= 1, Writable => False, Configurable => True,
                                     Accessor => True);
                  else
                     Add_Own (H.all, O, Key, Obj (Pair), Accessor => True, Enumerable => I.B /= 1);
                  end if;
               end if;
               if I.Code = Define_Getter then
                  H.Objects (Pair).Target := Oid (F);
               else
                  H.Objects (Pair).Home := Oid (F);
               end if;
               Sp := Sp - 1;
            end;
         when Define_Spread =>
            declare
               O   : constant Object_Id := Oid (Stack (Sp - 1));
               Src : constant Value := Stack (Sp);
            begin
               if Src.Kind = Object_Value or else Src.Kind = String_Value then
                  declare
                     Keys : Object_Id;
                     S    : constant Object_Id :=
                       (if Src.Kind = Object_Value then Oid (Src) else 0);
                  begin
                     New_Array (0, Keys);
                     if S /= 0 then
                        Own_Keys (S, Keys);
                     else
                        For_In_Keys (Src, Keys);
                     end if;
                     for K in 0 .. H.Objects (Keys).Length - 1 loop
                        exit when Pending;
                        declare
                           A : Atom;
                           V : Value;
                        begin
                           To_Key (Element (H.all, Keys, K), A);
                           Get (Src, A, V);
                           if not Pending then
                              Put (O, A, V);
                           end if;
                        end;
                     end loop;
                  end;
               end if;
               Sp := Sp - 1;
            end;
         when Object_Rest =>
            declare
               Src  : constant Value := Stack (Sp - I.A);
               O    : Object_Id;
               Keys : Object_Id;
            begin
               New_Object (H.all, Ordinary, Object_Proto, O);
               if Src.Kind = Object_Value then
                  New_Array (0, Keys);
                  Own_Keys (Oid (Src), Keys);
                  for K in 0 .. H.Objects (Keys).Length - 1 loop
                     declare
                        Key  : constant String_Id := Sid (Element (H.all, Keys, K));
                        A    : Atom;
                        Skip : Boolean := False;
                        V    : Value;
                     begin
                        Intern (H.all, Key, A);
                        for J in 1 .. I.A loop
                           if Sid (Stack (Sp - I.A + J)) = A then
                              Skip := True;
                           end if;
                        end loop;
                        if not Skip then
                           Get (Src, A, V);
                           exit when Pending;
                           Put (O, A, V);
                        end if;
                     end;
                  end loop;
               end if;
               Sp := Sp - I.A;
               Stack (Sp) := Obj (O);
            end;
         when Set_Proto_Of =>
            declare
               P : constant Value := Stack (Sp);
            begin
               if P.Kind = Object_Value then
                  Set_Proto (H.all, Oid (Stack (Sp - 1)), Oid (P));
               elsif P.Kind = Null_Kind then
                  Set_Proto (H.all, Oid (Stack (Sp - 1)), 0);
               end if;
               Sp := Sp - 1;
            end;
         when Delete_Named | Delete_Keyed =>
            declare
               Key    : Atom := I.A;
               Target : Value;
               R      : Boolean := True;
            begin
               if I.Code = Delete_Keyed then
                  To_Key (Stack (Sp), Key);
                  Sp := Sp - 1;
               end if;
               Target := Stack (Sp);
               if Target.Kind in Undefined | Null_Kind then
                  Throw_Type ("Cannot convert undefined or null to object");
               elsif Target.Kind = Object_Value then
                  Delete_Property (Oid (Target), Key, R);
                  if not R and then I.B = 1 then
                     Throw_Type ("Cannot delete property '" & Atom_Text (Key) & "' of "
                                 & Object_Label (Oid (Target)));
                  end if;
               end if;
               Stack (Sp) := Bool (R);
            end;
         when Op_In =>
            declare
               O : constant Value := Stack (Sp);
               A : Atom;
            begin
               if O.Kind /= Object_Value then
                  Throw_Type ("Cannot use 'in' operator to search for a key in a non-object");
               else
                  To_Key (Stack (Sp - 1), A);
                  if not Pending then
                     Stack (Sp - 1) := Bool (Has_Property (Oid (O), A));
                  end if;
               end if;
               Sp := Sp - 1;
            end;
         when Op_Instanceof =>
            declare
               R : Boolean;
            begin
               Instance_Of (Stack (Sp - 1), Stack (Sp), R);
               Sp := Sp - 1;
               Stack (Sp) := Bool (R);
            end;

         when Add =>
            declare
               A : constant Value := Stack (Sp - 1);
               B : constant Value := Stack (Sp);
            begin
               Sp := Sp - 1;
               if A.Kind = Number_Value and then B.Kind = Number_Value then
                  Stack (Sp) := Num (LF (A) + LF (B));
               elsif A.Kind = String_Value and then B.Kind = String_Value then
                  declare
                     S : String_Id;
                  begin
                     Concat (H.all, Sid (A), Sid (B), S);
                     if H.Full then
                        Out_Of_Memory;
                     end if;
                     Stack (Sp) := Str (S);
                  end;
               else
                  declare
                     R : Value;
                  begin
                     Add_Values (A, B, R);
                     Stack (Sp) := R;
                  end;
               end if;
            end;
         when Sub | Mul | Div | Modulo | Exp =>
            declare
               A : Value := Stack (Sp - 1);
               B : Value := Stack (Sp);
            begin
               if A.Kind /= Number_Value then
                  declare
                     T : constant Value := A;
                  begin
                     To_Numeric (T, A);
                  end;
               end if;
               if B.Kind /= Number_Value and then not Pending then
                  declare
                     T : constant Value := B;
                  begin
                     To_Numeric (T, B);
                  end;
               end if;
               Sp := Sp - 1;
               if (A.Kind = BigInt_Value or else B.Kind = BigInt_Value) and then not Pending then
                  declare
                     R : Value;
                  begin
                     Big_Arith (I.Code, A, B, R);
                     Stack (Sp) := R;
                  end;
                  return;
               end if;
               case I.Code is
                  when Sub => Stack (Sp) := Num (LF (A) - LF (B));
                  when Mul => Stack (Sp) := Num (LF (A) * LF (B));
                  when Div => Stack (Sp) := (Number_Value, Interpres.Doubles.Divide (A.P, B.P));
                  when Modulo =>
                     declare
                        X : constant Long_Float := LF (A);
                        Y : constant Long_Float := LF (B);
                     begin
                        if A.P < 2**63 and then Y > 0.0 and then X < 2.0**31 and then Y < 2.0**31
                          and then X = Long_Float'Floor (X) and then Y = Long_Float'Floor (Y)
                        then
                           Stack (Sp) := Num (Long_Float (Long_Long_Integer (X) mod Long_Long_Integer (Y)));
                        else
                           Stack (Sp) := (Number_Value, Interpres.Doubles.Remainder (A.P, B.P));
                        end if;
                     end;
                  when others => Stack (Sp) := (Number_Value, Interpres.Doubles.Power (A.P, B.P));
               end case;
            end;
         when Shl | Sar | Shr | Bit_And | Bit_Or | Bit_Xor =>
            if Stack (Sp - 1).Kind /= Number_Value or else Stack (Sp).Kind /= Number_Value then
               declare
                  X, Y : Value;
               begin
                  To_Numeric (Stack (Sp - 1), X);
                  if not Pending then
                     To_Numeric (Stack (Sp), Y);
                  end if;
                  if Pending then
                     return;
                  end if;
                  if X.Kind = BigInt_Value or else Y.Kind = BigInt_Value then
                     declare
                        R : Value;
                     begin
                        Big_Arith (I.Code, X, Y, R);
                        Sp := Sp - 1;
                        Stack (Sp) := R;
                     end;
                     return;
                  end if;
                  Stack (Sp - 1) := X;
                  Stack (Sp) := Y;
               end;
            end if;
            declare
               A, B : Integer_32;
               R    : Long_Float;
            begin
               To_Int32 (Stack (Sp - 1), A);
               To_Int32 (Stack (Sp), B);
               declare
                  UA : constant Unsigned_32 := Unsigned_32'Mod (A);
                  UB : constant Unsigned_32 := Unsigned_32'Mod (B);
                  N  : constant Natural := Natural (UB and 31);
                  U  : Unsigned_32;
               begin
                  case I.Code is
                     when Shl => U := Shift_Left (UA, N);
                     when Sar => U := Shift_Right_Arithmetic (UA, N);
                     when Shr => U := Shift_Right (UA, N);
                     when Bit_And => U := UA and UB;
                     when Bit_Or => U := UA or UB;
                     when others => U := UA xor UB;
                  end case;
                  if I.Code = Shr or else U < 2**31 then
                     R := Long_Float (U);
                  else
                     R := Long_Float (U) - 2.0**32;
                  end if;
               end;
               Sp := Sp - 1;
               Stack (Sp) := Num (R);
            end;
         when Strict_Eq | Strict_Ne =>
            declare
               A : constant Value := Stack (Sp - 1);
               B : constant Value := Stack (Sp);
               R : Boolean;
            begin
               if A.Kind = Number_Value and then B.Kind = Number_Value then
                  R := LF (A) = LF (B);
               else
                  R := Strict_Equal (A, B);
               end if;
               Sp := Sp - 1;
               Stack (Sp) := Bool (R = (I.Code = Strict_Eq));
            end;
         when Eq | Ne =>
            declare
               R : Boolean;
            begin
               Loose_Equal (Stack (Sp - 1), Stack (Sp), R);
               Sp := Sp - 1;
               Stack (Sp) := Bool (R = (I.Code = Eq));
            end;
         when Lt | Gt | Le | Ge =>
            declare
               A : constant Value := Stack (Sp - 1);
               B : constant Value := Stack (Sp);
               R : Boolean;
            begin
               if A.Kind = Number_Value and then B.Kind = Number_Value then
                  case I.Code is
                     when Lt => R := LF (A) < LF (B);
                     when Gt => R := LF (A) > LF (B);
                     when Le => R := LF (A) <= LF (B);
                     when others => R := LF (A) >= LF (B);
                  end case;
               else
                  declare
                     X : Value;
                  begin
                     case I.Code is
                        when Lt =>
                           Less_Than (A, B, True, X);
                           R := X = True_Value;
                        when Gt =>
                           Less_Than (B, A, False, X);
                           R := X = True_Value;
                        when Le =>
                           Less_Than (B, A, False, X);
                           R := X = False_Value;
                        when others =>
                           Less_Than (A, B, True, X);
                           R := X = False_Value;
                     end case;
                  end;
               end if;
               Sp := Sp - 1;
               Stack (Sp) := Bool (R);
            end;
         when Neg | Plus | To_Numeric =>
            declare
               V : Value := Stack (Sp);
            begin
               if V.Kind /= Number_Value then
                  declare
                     T : constant Value := V;
                  begin
                     if I.Code = Plus then
                        To_Number (T, V);
                     else
                        To_Numeric (T, V);
                     end if;
                  end;
               end if;
               if V.Kind = BigInt_Value then
                  if I.Code = Neg then
                     V := New_Big (Interpres.Bignum."-" (Big_Of (V)));
                  end if;
               elsif I.Code = Neg then
                  V.P := Interpres.Doubles.Negate (V.P);
               end if;
               Stack (Sp) := V;
            end;
         when Inc | Dec =>
            declare
               V : Value := Stack (Sp);
            begin
               if V.Kind /= Number_Value then
                  To_Numeric (Stack (Sp), V);
               end if;
               if V.Kind = BigInt_Value then
                  declare
                     use Interpres.Bignum;
                  begin
                     Stack (Sp) := New_Big ((if I.Code = Inc then Big_Of (V) + Make (1) else Big_Of (V) - Make (1)));
                  end;
               else
                  Stack (Sp) := Num (LF (V) + (if I.Code = Inc then 1.0 else -1.0));
               end if;
            end;
         when Put_Local =>
            Stack (Base + I.A) := Stack (Sp);
            Sp := Sp - 1;
         when Op_Not =>
            Stack (Sp) := Bool (not To_Boolean (Stack (Sp)));
         when Bit_Not =>
            if Stack (Sp).Kind /= Number_Value then
               declare
                  X : Value;
               begin
                  To_Numeric (Stack (Sp), X);
                  if X.Kind = BigInt_Value then
                     Stack (Sp) := New_Big (Interpres.Bignum."not" (Big_Of (X)));
                     return;
                  end if;
                  Stack (Sp) := X;
               end;
            end if;
            declare
               A : Integer_32;
            begin
               To_Int32 (Stack (Sp), A);
               declare
                  U : constant Unsigned_32 := not Unsigned_32'Mod (A);
               begin
                  Stack (Sp) := Num ((if U < 2**31 then Long_Float (U) else Long_Float (U) - 2.0**32));
               end;
            end;
         when Op_Typeof =>
            Stack (Sp) := Str (Type_Name (Stack (Sp)));
         when To_String =>
            if Stack (Sp).Kind /= String_Value then
               declare
                  S : String_Id;
               begin
                  To_String (Stack (Sp), S);
                  Stack (Sp) := Str (S);
               end;
            end if;
         when To_Property_Key =>
            declare
               A : Atom;
            begin
               To_Key (Stack (Sp), A);
               Stack (Sp) := Str (A);
            end;

         when Jump =>
            PC := I.A;
         when Jump_If_False =>
            declare
               V : constant Value := Stack (Sp);
            begin
               Sp := Sp - 1;
               if (if V.Kind = Boolean_Value then V.P = 0 else not To_Boolean (V)) then
                  PC := I.A;
               end if;
            end;
         when Jump_If_True =>
            declare
               V : constant Value := Stack (Sp);
            begin
               Sp := Sp - 1;
               if (if V.Kind = Boolean_Value then V.P /= 0 else To_Boolean (V)) then
                  PC := I.A;
               end if;
            end;
         when Jump_If_False_Keep =>
            if To_Boolean (Stack (Sp)) then
               Sp := Sp - 1;
            else
               PC := I.A;
            end if;
         when Jump_If_True_Keep =>
            if To_Boolean (Stack (Sp)) then
               PC := I.A;
            else
               Sp := Sp - 1;
            end if;
         when Jump_If_Not_Nullish_Keep =>
            if Stack (Sp).Kind in Undefined | Null_Kind | Empty then
               Sp := Sp - 1;
            else
               PC := I.A;
            end if;
         when Jump_If_Nullish =>
            if Stack (Sp).Kind in Undefined | Null_Kind | Empty then
               Sp := Sp - I.C;
               Stack (Sp) := Undefined_Value;
               PC := I.A;
            end if;
         when Jump_If_Not_Empty =>
            if Stack (Sp).Kind in Undefined | Empty then
               Sp := Sp - 1;
            else
               PC := I.A;
            end if;

         when Make_Closure =>
            declare
               O : Object_Id;
            begin
               New_Object (H.all, Script_Function, Function_Proto, O);
               H.Objects (O).Code := I.A;
               H.Objects (O).Context := Ctx;
               if Pg.Funcs (I.A).Is_Arrow then
                  H.Objects (O).Is_Arrow := True;
                  H.Objects (O).This_Value := Frames (Fr).This;
                  if Frames (Fr).Callee /= 0 then
                     H.Objects (O).Home := H.Objects (Frames (Fr).Callee).Home;
                  end if;
               end if;
               Sp := Sp + 1;
               Stack (Sp) := Obj (O);
            end;
         when Call =>
            declare
               Entered : Boolean;
            begin
               Start_Call (Sp - I.A - 1, I.A, False, Undefined_Value, Entered);
            end;
         when Call_Spread =>
            declare
               A       : constant Object_Id := Oid (Stack (Sp));
               N       : constant Natural := H.Objects (A).Length;
               F_At    : constant Natural := Sp - 2;
               Entered : Boolean;
            begin
               if F_At + N + 64 > Max_Stack then
                  Too_Deep;
               else
                  for K in 0 .. N - 1 loop
                     Stack (F_At + 2 + K) := Element (H.all, A, K);
                     if Stack (F_At + 2 + K).Kind = Empty then
                        Stack (F_At + 2 + K) := Undefined_Value;
                     end if;
                  end loop;
                  Sp := F_At + 1 + N;
                  Start_Call (F_At, N, False, Undefined_Value, Entered);
               end if;
            end;
         when Construct =>
            declare
               Entered : Boolean;
            begin
               Start_Construct (Sp - I.A, I.A, Entered);
            end;
         when Construct_Spread =>
            declare
               A       : constant Object_Id := Oid (Stack (Sp));
               N       : constant Natural := H.Objects (A).Length;
               F_At    : constant Natural := Sp - 1;
               Entered : Boolean;
            begin
               if F_At + N + 64 > Max_Stack then
                  Too_Deep;
               else
                  for K in 0 .. N - 1 loop
                     Stack (F_At + 1 + K) := Element (H.all, A, K);
                     if Stack (F_At + 1 + K).Kind = Empty then
                        Stack (F_At + 1 + K) := Undefined_Value;
                     end if;
                  end loop;
                  Sp := F_At + N;
                  Start_Construct (F_At, N, Entered);
               end if;
            end;
         when Return_Op =>
            declare
               V : Value := Stack (Sp);
               F : Frame renames Frames (Fr);
            begin
               if F.Construct and then V.Kind /= Object_Value then
                  V := F.This;
                  if V.Kind = Empty then
                     Throw_Reference (No_Super);
                     return;
                  end if;
               end if;
               Ctx := F.Caller_Ctx;
               PC := F.Ret_PC;
               Sp := F.Result_At;
               Stack (Sp) := V;
               Fr := Fr - 1;
               Base := Frames (Fr).Base;
               Leave := Fr < Entry_Fr;
            end;
         when Check_Object =>
            if Stack (Sp).Kind in Undefined | Null_Kind | Empty then
               Throw_Type ("Cannot destructure '" & Atom_Text (Type_Name (Stack (Sp)))
                           & "' as it is " & Atom_Text (Type_Name (Stack (Sp))) & ".");
            end if;
         when Throw =>
            Throw_Value (Stack (Sp));
         when Dynamic_Import =>
            declare
               V : Value;
            begin
               Import_Dynamic (Stack (Sp), I.B, V);
               Stack (Sp) := V;
            end;
         when Import_Meta =>
            declare
               V : Value;
            begin
               Import_Meta_Of (I.B, V);
               Sp := Sp + 1;
               Stack (Sp) := V;
            end;
         when Push_BigInt =>
            Sp := Sp + 1;
            Stack (Sp) := New_Big (Interpres.Bignum.Literal (Atom_Text (I.A)));
         when Make_Regexp =>
            declare
               V : Value;
            begin
               New_RegExp (String_Id (I.A), String_Id (I.B), RegExp_Proto, V, Cached => True);
               if not Pending then
                  Sp := Sp + 1;
                  Stack (Sp) := V;
               end if;
            end;

         when Throw_Error =>
            declare
               Message : constant String :=
                 (case I.B is
                     when 1 => "Assignment to constant variable.",
                     when 2 => "Regular expressions are not supported yet",
                     when others => "error");
            begin
               case I.A is
                  when 1 => Throw_Reference (Message);
                  when 2 => Throw_Value (Make_Error (Syntax_Error_Proto, Message));
                  when 3 => Throw_Range (Message);
                  when others => Throw_Type (Message);
               end case;
            end;
         when Try_Begin =>
            if Handler_Top = Max_Handlers then
               Too_Deep;
            else
               Handler_Top := Handler_Top + 1;
               Handlers (Handler_Top) := (Fr => Fr, PC => I.A, Sp => Sp, Ctx => Ctx);
            end if;
         when Try_End =>
            Handler_Top := Handler_Top - 1;
         when Push_Exception =>
            Sp := Sp + 1;
            Stack (Sp) := Caught;

         when For_In_Start =>
            declare
               Keys : Object_Id;
               It   : Object_Id;
            begin
               For_In_Keys (Stack (Sp), Keys);
               Make_Iterator (Obj (Keys), It);
               H.Objects (It).Target := (if Stack (Sp).Kind = Object_Value then Oid (Stack (Sp)) else 0);
               Stack (Sp) := Obj (It);
            end;
         when Iter_Start =>
            declare
               It : Object_Id;
            begin
               Make_Iterator (Stack (Sp), It);
               Stack (Sp) := Obj (It);
            end;
         when For_In_Next | Iter_Next =>
            declare
               V    : Value;
               Done : Boolean;
            begin
               loop
                  Iterator_Step (Oid (Stack (Sp)), V, Done);
                  exit when Done or else Pending or else I.Code = Iter_Next
                    or else H.Objects (Oid (Stack (Sp))).Target = 0
                    or else Still_There (H.Objects (Oid (Stack (Sp))).Target, Sid (V));
               end loop;
               if Done then
                  Sp := Sp - 1;
                  PC := I.A;
               else
                  Sp := Sp + 1;
                  Stack (Sp) := V;
               end if;
            end;
         when Iter_Value =>
            declare
               V    : Value;
               Done : Boolean;
            begin
               Iterator_Step (Oid (Stack (Sp)), V, Done);
               Sp := Sp + 1;
               Stack (Sp) := V;
            end;
         when Iter_Rest =>
            declare
               A    : Object_Id;
               V    : Value;
               Done : Boolean;
            begin
               New_Array (0, A);
               loop
                  Iterator_Step (Oid (Stack (Sp)), V, Done);
                  exit when Done or else Pending;
                  Push (A, V);
               end loop;
               Sp := Sp + 1;
               Stack (Sp) := Obj (A);
            end;
         when Iter_Close =>
            declare
               It : constant Object_Id := Oid (Stack (Sp));
            begin
               Sp := Sp - 1;
               if H.Objects (It).Class = Iterator_Object and then H.Objects (It).Home = 3 then
                  H.Objects (It).Home := 4;
                  declare
                     F, Ignored : Value;
                  begin
                     Get (H.Objects (It).This_Value, A_Return, F);
                     if not Pending and then Is_Callable (F) then
                        Call_Value (F, H.Objects (It).This_Value, No_Args, Ignored);
                     end if;
                  end;
               end if;
            end;
         when Yield_Op | Await_Op =>
            declare
               V : constant Value := Stack (Sp);
               G : constant Natural := Frames (Fr).Gen;
               F : constant Frame := Frames (Fr);
            begin
               if G = 0 then
                  Throw_Type ((if I.Code = Await_Op then "await is only valid in async functions"
                               else "yield is only valid in generators"));
                  return;
               end if;
               Sp := Sp - 1;
               Gens (G).PC := PC;
               Gens (G).Ctx := Ctx;
               Save_Segment (G);
               Gens (G).NH := 0;
               while Handler_Top > 0 and then Handlers (Handler_Top).Fr = Fr loop
                  if Gens (G).NH = Max_Gen_Handlers then
                     Too_Deep;
                     return;
                  end if;
                  Gens (G).NH := Gens (G).NH + 1;
                  Gens (G).Hs (Gens (G).NH) := (PC => Handlers (Handler_Top).PC,
                                                Rel_Sp => Handlers (Handler_Top).Sp - Base,
                                                Ctx => Handlers (Handler_Top).Ctx);
                  Handler_Top := Handler_Top - 1;
               end loop;
               Gens (G).State := Gen_Suspended;
               Suspended := True;
               Ctx := F.Caller_Ctx;
               PC := F.Ret_PC;
               Sp := F.Result_At;
               Stack (Sp) := V;
               Fr := Fr - 1;
               Base := Frames (Fr).Base;
               Leave := Fr < Entry_Fr;
            end;
         when Push_Module =>
            declare
               M : constant Natural := Find_Module (Atom_Text (I.A), Current_Module);
            begin
               Sp := Sp + 1;
               Stack (Sp) := (if M = 0 then Undefined_Value else Obj (Modules (M).NS));
               if M = 0 then
                  Throw_Type ("Cannot find module '" & Atom_Text (I.A) & "'");
               end if;
            end;
         when Load_Namespace =>
            Sp := Sp + 1;
            Stack (Sp) := Obj (Modules (Current_Module).NS);
         when Export_Binding =>
            declare
               C : Context_Id := Ctx;
               G : Object_Id;
            begin
               for K in 1 .. I.C loop
                  C := H.Contexts (C).Parent;
               end loop;
               New_Object (H.all, Native_Function, Function_Proto, G);
               H.Objects (G).Native := Native_Id'Pos (N_Binding_Get);
               H.Objects (G).Code := I.A;
               H.Objects (G).Context := C;
               H.Objects (G).This_Value := Int_Value (Long_Long_Integer (I.B));
               Export_Getter (Oid (Stack (Sp)), I.A, G);
            end;
         when Export_From =>
            Export_Via (Oid (Stack (Sp - 1)), I.A, Oid (Stack (Sp)), I.B);
         when Export_Star =>
            declare
               NS   : constant Object_Id := Oid (Stack (Sp - 1));
               M    : constant Object_Id := Oid (Stack (Sp));
               Keys : Object_Id;
               K    : Atom;
               Slot : Slot_Index;
               E    : Shape_Id;
            begin
               New_Array (0, Keys);
               Own_Keys (M, Keys, Enumerable_Only => False);
               for J in 0 .. H.Objects (Keys).Length - 1 loop
                  K := Sid (Element (H.all, Keys, J));
                  Find_Own (H.all, NS, K, Slot, E);
                  if Slot = 0 and then To_UTF8 (H.all, K) /= "default" then
                     Export_Via (NS, K, M, K);
                  end if;
               end loop;
               Sp := Sp - 1;
            end;
         when Make_Class =>
            declare
               F, P    : Object_Id;
               F_Proto : Object_Id := Function_Proto;
               P_Proto : Object_Id := Object_Proto;
               Ok      : Boolean := True;
            begin
               if I.B = 1 then
                  declare
                     Super : constant Value := Stack (Sp);
                     PV    : Value;
                  begin
                     Sp := Sp - 1;
                     if Super.Kind = Null_Kind then
                        P_Proto := 0;
                     elsif not Is_Callable (Super) then
                        Throw_Type ("Class extends value " & (if Super.Kind = Object_Value then "[object Object]"
                                    else Atom_Text (Type_Name (Super))) & " is not a constructor or null");
                        Ok := False;
                     else
                        F_Proto := Oid (Super);
                        Get (Super, A_Prototype, PV);
                        if PV.Kind = Object_Value then
                           P_Proto := Oid (PV);
                        elsif PV.Kind = Null_Kind then
                           P_Proto := 0;
                        else
                           Throw_Type ("Class extends value does not have valid prototype property");
                           Ok := False;
                        end if;
                     end if;
                  end;
               end if;
               if Ok then
                  New_Object (H.all, Script_Function, F_Proto, F);
                  H.Objects (F).Code := I.A;
                  H.Objects (F).Context := Ctx;
                  H.Objects (F).Is_Class := True;
                  H.Objects (F).Derived := I.B = 1;
                  New_Object (H.all, Ordinary, P_Proto, P);
                  Add_Own (H.all, P, A_Constructor, Obj (F), Enumerable => False);
                  Add_Own (H.all, F, A_Prototype, Obj (P), Enumerable => False, Writable => False,
                           Configurable => False);
                  Stack (Sp + 1) := Obj (F);
                  Stack (Sp + 2) := Obj (P);
                  Sp := Sp + 2;
               end if;
            end;
         when Set_Home =>
            H.Objects (Oid (Stack (Sp))).Home := Oid (Stack (Sp - I.C));
         when Set_Field_Init =>
            H.Objects (Oid (Stack (Sp - 2))).Target := Oid (Stack (Sp));
            Sp := Sp - 1;
         when Super_Call | Super_Call_Spread =>
            declare
               Callee : constant Object_Id := Frames (Fr).Callee;
               Parent : constant Object_Id := H.Objects (Callee).Proto;
               N      : Natural;
               First  : Natural;
            begin
               if I.Code = Super_Call then
                  N := I.A;
                  First := Sp - N + 1;
               else
                  N := H.Objects (Oid (Stack (Sp))).Length;
                  First := 0;
               end if;
               declare
                  Args : Value_Array (1 .. N);
                  R    : Value;
               begin
                  for K in 1 .. N loop
                     if I.Code = Super_Call then
                        Args (K) := Stack (First + K - 1);
                     else
                        Args (K) := Element (H.all, Oid (Stack (Sp)), K - 1);
                        if Args (K).Kind = Empty then
                           Args (K) := Undefined_Value;
                        end if;
                     end if;
                  end loop;
                  Sp := (if I.Code = Super_Call then Sp - N else Sp - 1);
                  if Frames (Fr).This.Kind /= Empty then
                     Throw_Reference ("Super constructor may only be called once");
                  elsif Parent = 0 or else not Is_Callable (Obj (Parent)) then
                     Throw_Type ("Super constructor null of anonymous class is not a constructor");
                  else
                     Construct_Value (Obj (Parent), Args, Frames (Fr).New_Target, R);
                     if not Pending then
                        Frames (Fr).This := R;
                        if H.Objects (Callee).Target /= 0 then
                           declare
                              Ignored : Value;
                           begin
                              Call_Value (Obj (H.Objects (Callee).Target), R, No_Args, Ignored);
                           end;
                        end if;
                        Sp := Sp + 1;
                        Stack (Sp) := R;
                     end if;
                  end if;
               end;
            end;
         when Load_Super_Proto =>
            declare
               Home : constant Object_Id :=
                 (if Frames (Fr).Callee /= 0 then H.Objects (Frames (Fr).Callee).Home else 0);
            begin
               Sp := Sp + 1;
               Stack (Sp) := (if Home = 0 then Undefined_Value
                              elsif H.Objects (Home).Proto = 0 then Null_Value
                              else Obj (H.Objects (Home).Proto));
            end;
      end case;
   end Step;

   ------------------------------------------------------------------------
   --  Compiled code (off unless INTERPRES_JIT is 1)
   ------------------------------------------------------------------------

   --  Hot functions are compiled to machine code, which shares the stack,
   --  the frames and the caches with the loop below. The loop enters it at
   --  an instruction marked Has_Native and gets back the instruction to go
   --  on with.
   package Jit is
      On : Boolean := False;
      procedure Start;                   --  the engine's tables are made
      procedure Warm (F : Natural);      --  F was called, or a loop of it turned
      --  Run the code at PC (marked) until it leaves: PC, Sp, Base, and the
      --  VM's Fr and Ctx are then as the loop has them before PC.
      procedure Run (PC, Sp, Base : in out Natural; Entry_Fr : Natural);
   end Jit;
   package body Jit is separate;

   ------------------------------------------------------------------------
   --  The garbage collector (see interpres-vm-collect.adb)
   ------------------------------------------------------------------------

   Started      : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;     --  performance.now () is since then

   --  The system's clock, asked directly: Ada.Calendar reads the zone file
   --  first, which a sandbox does not let it do.
   type Clock_Reading is record
      Seconds, Nanos : Long_Long_Integer := 0;
   end record with Convention => C;
   function Clock_Gettime (Clock : Integer; T : access Clock_Reading) return Integer
   with Import, Convention => C, External_Name => "clock_gettime";

   --  Whole milliseconds since 1970.
   function Time_Ms return Long_Float is
      T : aliased Clock_Reading;
   begin
      return (if Clock_Gettime (0, T'Access) /= 0 then 0.0
              else Long_Float (T.Seconds * 1000 + T.Nanos / 1_000_000));
   end Time_Ms;

   Metas        : array (1 .. Max_Modules) of Object_Id := [others => 0];   --  each module's import.meta
   Native_Stack : System.Address := System.Null_Address;   --  where the machine's stack was when a run began
   Native_Top   : System.Address := System.Null_Address;   --  ... and where it was when this collection did
   Base_Objects : Natural := 0;        --  the engine's own, never freed
   Base_Strings : Natural := 0;
   GC_Tag       : Unsigned_8 := 1;     --  the marks of what the last collection kept
   GC_Count     : Natural := 0;
   --  INTERPRES_GC: off, log (a line for each collection), or a number N
   --  to collect at every Nth chance (for tests, with a check that nothing
   --  freed is still in use).
   GC_On        : Boolean := True;
   GC_Log       : Boolean := False;
   GC_Check     : Boolean := False;
   GC_Every     : Natural := 0;
   GC_Wait      : Natural := 0;

   procedure Collect;
   procedure Collect is separate;

   --  The registers a caller may have values in are saved in the frame this
   --  is called from.
   procedure Save_Registers with Import, Convention => Intrinsic, External_Name => "__builtin_unwind_init";

   --  H.Due, between two instructions. The machine's stack is looked through
   --  from here, not from Collect's larger frame, which has what earlier
   --  calls left in it.
   procedure Safe_Point with No_Inline;
   procedure Safe_Point is
      Here : aliased Unsigned_64;
   begin
      Save_Registers;
      Native_Top := Here'Address;
      if not GC_On then
         H.Due := False;
      elsif GC_Every = 0 then
         H.Due := False;
         Collect;
      else
         GC_Wait := GC_Wait + 1;
         if GC_Wait >= GC_Every then
            GC_Wait := 0;
            Collect;
         end if;
      end if;
   end Safe_Point;

   --  Before the first collection.
   procedure Start_Collector is
      package Env renames Ada.Environment_Variables;
      Mode : constant String :=
        (if not Isolated and then Env.Exists ("INTERPRES_GC") then Env.Value ("INTERPRES_GC") else "");
   begin
      Base_Objects := H.Obj_Count;
      Base_Strings := H.Str_Count;
      Gen_Limit := 1000;
      H.Obj_Limit := 2**19;
      H.Str_Limit := 2**20;
      H.Shape_Limit := 2**16;
      H.Unit_Limit := 2**23;
      H.Slot_Limit := 2**21;
      if Mode = "off" then
         GC_On := False;
         H.Slot_Limit := Max_Slots - Slot_Margin;
      elsif Mode = "log" then
         GC_Log := True;
      elsif Mode'Length in 1 .. 9 and then (for all C of Mode => C in '0' .. '9') then
         GC_Every := Natural'Value (Mode);
         GC_Check := True;
         H.Due := True;
      end if;
   end Start_Collector;

   --  The loop is made twice, so that without the JIT it has none of the
   --  JIT's tests.
   generic
      Jit_On : Boolean;
   procedure Execute_Loop (Entry_Fr : Natural; Floor0 : Integer);

   procedure Execute_Loop (Entry_Fr : Natural; Floor0 : Integer) is
      --  The one place without Ada's checks: what it indexes with comes from
      --  the compiler (registers, constants, caches) or is tested here.
      pragma Suppress (All_Checks);
      --  Copied for the loop: they do not change while it runs.
      H      : constant Store_Access := VM.H;
      Caches : constant Cache_Access := VM.Caches;
      Floor  : constant Natural := (if Floor0 < 0 then Handler_Top else Floor0);
      Code   : Code_Pool renames Pg.Code;
      Consts : Constant_Pool renames Pg.Consts;
      L_PC   : Natural := PC;
      L_Sp   : Natural := Sp;
      L_Base : Natural := Base;
      Slow   : Boolean;
      Leave  : Boolean;

      --  To := From a field at a time. A value is often read again just
      --  after it is written, as a kind and a payload: written and read at
      --  the same widths, it comes straight from the store buffer.
      procedure Copy (To : out Value; From : Value) with Inline_Always;
      procedure Copy (To : out Value; From : Value) is
      begin
         To.Kind := From.Kind;
         To.P := From.P;
      end Copy;
      procedure Push_Copy (From : Value) with Inline_Always;
      procedure Push_Copy (From : Value) is
      begin
         L_Sp := L_Sp + 1;
         Copy (Stack (L_Sp), From);
      end Push_Copy;
      procedure Set_Bool (To : out Value; B : Boolean) with Inline_Always;
      procedure Set_Bool (To : out Value; B : Boolean) is
      begin
         To.Kind := Boolean_Value;
         To.P := Boolean'Pos (B);
      end Set_Bool;
      procedure Set_Num (To : out Value; X : Long_Float) with Inline_Always;
      procedure Set_Num (To : out Value; X : Long_Float) is
      begin
         To.Kind := Number_Value;
         To.P := To_Bits (X);
      end Set_Num;
      --  The truth of V, which is not an object for the quick kinds.
      function Truth (V : Value) return Boolean is
        (case V.Kind is
            when Boolean_Value => V.P /= 0,
            when Object_Value => True,
            when Undefined | Null_Kind => False,
            when others => To_Boolean (V)) with Inline_Always;

      --  B is what the instruction leaves on the stack (its operands
      --  already taken off). When a conditional jump on it comes next, it
      --  is made here.
      procedure Answer (B : Boolean) with Inline_Always;
      procedure Answer (B : Boolean) is
      begin
         if Code (L_PC).Code = Jump_If_False then
            L_PC := (if B then L_PC + 1 else Code (L_PC).A);
         else
            L_Sp := L_Sp + 1;
            Set_Bool (Stack (L_Sp), B);
         end if;
      end Answer;

      --  One copy of these for each operator, so the operator is chosen by
      --  the dispatch alone.
      procedure Arithmetic (O : Op) with Inline_Always;
      procedure Arithmetic (O : Op) is
         A : Value renames Stack (L_Sp - 1);
         B : Value renames Stack (L_Sp);
      begin
         if A.Kind = Number_Value and then B.Kind = Number_Value then
            A.P := To_Bits ((case O is
                                when Add => To_LF (A.P) + To_LF (B.P),
                                when Sub => To_LF (A.P) - To_LF (B.P),
                                when others => To_LF (A.P) * To_LF (B.P)));
            L_Sp := L_Sp - 1;
         else
            Slow := True;
         end if;
      end Arithmetic;

      procedure Compare (O : Op) with Inline_Always;
      procedure Compare (O : Op) is
         A : Value renames Stack (L_Sp - 1);
         B : Value renames Stack (L_Sp);
      begin
         if A.Kind = Number_Value and then B.Kind = Number_Value then
            declare
               X : constant Long_Float := To_LF (A.P);
               Y : constant Long_Float := To_LF (B.P);
            begin
               L_Sp := L_Sp - 2;
               Answer ((case O is
                           when Lt => X < Y, when Gt => X > Y, when Le => X <= Y, when Ge => X >= Y,
                           when Strict_Eq => X = Y, when others => X /= Y));
            end;
         elsif O in Strict_Eq | Strict_Ne and then B.Kind /= BigInt_Value
           and then (A.P = B.P or else A.Kind /= String_Value or else B.Kind /= String_Value)
           and then A.Kind /= Empty and then B.Kind /= Empty
         then
            --  The same kind and payload, or not equal at all: only two
            --  strings (or BigInts) need a closer look.
            L_Sp := L_Sp - 2;
            Answer ((A.Kind = B.Kind and then A.P = B.P) = (O = Strict_Eq));
         else
            Slow := True;
         end if;
      end Compare;
   begin
      loop
         if Jit_On and then Code (L_PC).Has_Native then
            Jit.Run (L_PC, L_Sp, L_Base, Entry_Fr);
         end if;
         --  The instruction the code left at is done here, so each turn of
         --  this loop goes forward.
         declare
            I : Instruction renames Code (L_PC);
         begin
            L_PC := L_PC + 1;
            Slow := False;
            case I.Code is
               when Nop =>
                  null;
               when Pop =>
                  L_Sp := L_Sp - 1;
               when Dup =>
                  Push_Copy (Stack (L_Sp));
               when Swap =>
                  declare
                     T : constant Value := Stack (L_Sp);
                  begin
                     Copy (Stack (L_Sp), Stack (L_Sp - 1));
                     Copy (Stack (L_Sp - 1), T);
                  end;
               when Dup2 =>
                  Copy (Stack (L_Sp + 1), Stack (L_Sp - 1));
                  Copy (Stack (L_Sp + 2), Stack (L_Sp));
                  L_Sp := L_Sp + 2;
               when Rot3 =>
                  declare
                     T : constant Value := Stack (L_Sp);
                  begin
                     Copy (Stack (L_Sp), Stack (L_Sp - 1));
                     Copy (Stack (L_Sp - 1), Stack (L_Sp - 2));
                     Copy (Stack (L_Sp - 2), T);
                  end;
               when Push_Undefined =>
                  Push_Copy (Undefined_Value);
               when Push_Null =>
                  Push_Copy (Null_Value);
               when Push_Empty =>
                  Push_Copy (Empty_Value);
               when Push_True =>
                  Push_Copy (True_Value);
               when Push_False =>
                  Push_Copy (False_Value);
               when Push_Number =>
                  L_Sp := L_Sp + 1;
                  Stack (L_Sp).Kind := Number_Value;
                  Stack (L_Sp).P := Consts (I.A);
               when Push_String =>
                  Push_Copy (Str (I.A));
               when Load_Local =>
                  Push_Copy (Stack (L_Base + I.A));
               when Store_Local =>
                  Copy (Stack (L_Base + I.A), Stack (L_Sp));
               when Put_Local =>
                  Copy (Stack (L_Base + I.A), Stack (L_Sp));
                  L_Sp := L_Sp - 1;
               when Load_Ctx =>
                  declare
                     C : Context_Id := Ctx;
                  begin
                     for K in 1 .. I.A loop
                        C := H.Contexts (C).Parent;
                     end loop;
                     Push_Copy (H.Slots (H.Contexts (C).Slots + I.B));
                  end;
               when Store_Ctx =>
                  declare
                     C : Context_Id := Ctx;
                  begin
                     for K in 1 .. I.A loop
                        C := H.Contexts (C).Parent;
                     end loop;
                     Copy (H.Slots (H.Contexts (C).Slots + I.B), Stack (L_Sp));
                  end;
               when Check_Local | Check_Ctx =>
                  Slow := Stack (L_Sp).Kind = Empty;
               when Load_This =>
                  if Frames (Fr).This.Kind = Empty then
                     Slow := True;
                  else
                     Push_Copy (Frames (Fr).This);
                  end if;
               when Pop_Context =>
                  Ctx := H.Contexts (Ctx).Parent;
               when Add =>
                  Arithmetic (Add);
               when Sub =>
                  Arithmetic (Sub);
               when Mul =>
                  Arithmetic (Mul);
               when Lt =>
                  Compare (Lt);
               when Gt =>
                  Compare (Gt);
               when Le =>
                  Compare (Le);
               when Ge =>
                  Compare (Ge);
               when Strict_Eq =>
                  Compare (Strict_Eq);
               when Strict_Ne =>
                  Compare (Strict_Ne);
               when Eq | Ne =>
                  declare
                     A : Value renames Stack (L_Sp - 1);
                     B : Value renames Stack (L_Sp);
                  begin
                     if A.Kind = Number_Value and then B.Kind = Number_Value then
                        L_Sp := L_Sp - 2;
                        Answer ((To_LF (A.P) = To_LF (B.P)) = (I.Code = Eq));
                     elsif B.Kind in Undefined | Null_Kind then
                        L_Sp := L_Sp - 2;
                        Answer ((A.Kind in Undefined | Null_Kind | Empty) = (I.Code = Eq));
                     else
                        Slow := True;
                     end if;
                  end;
               when Shl | Sar | Shr | Bit_And | Bit_Or | Bit_Xor =>
                  declare
                     A : Value renames Stack (L_Sp - 1);
                     B : Value renames Stack (L_Sp);
                  begin
                     if A.Kind = Number_Value and then B.Kind = Number_Value then
                        declare
                           UA : constant Unsigned_32 := Word_Of (A.P);
                           UB : constant Unsigned_32 := Word_Of (B.P);
                           N  : constant Natural := Natural (UB and 31);
                        begin
                           if I.Code = Shr then
                              A.P := To_Bits (Long_Float (Shift_Right (UA, N)));
                           else
                              A.P := To_Bits (Long_Float (To_Signed
                                (case I.Code is
                                    when Shl => Shift_Left (UA, N),
                                    when Sar => Shift_Right_Arithmetic (UA, N),
                                    when Bit_And => UA and UB,
                                    when Bit_Or => UA or UB,
                                    when others => UA xor UB)));
                           end if;
                        end;
                        L_Sp := L_Sp - 1;
                     else
                        Slow := True;
                     end if;
                  end;
               when Op_Not =>
                  L_Sp := L_Sp - 1;
                  Answer (not Truth (Stack (L_Sp + 1)));
               when Neg =>
                  if Stack (L_Sp).Kind = Number_Value then
                     Stack (L_Sp).P := Stack (L_Sp).P xor 2**63;
                  else
                     Slow := True;
                  end if;
               when Div | Modulo =>
                  declare
                     A : Value renames Stack (L_Sp - 1);
                     B : Value renames Stack (L_Sp);
                  begin
                     Slow := True;
                     if A.Kind = Number_Value and then B.Kind = Number_Value then
                        declare
                           X : constant Long_Float := To_LF (A.P);
                           Y : constant Long_Float := To_LF (B.P);
                        begin
                           if I.Code = Div then
                              if Y /= 0.0 then
                                 A.P := To_Bits (X / Y);
                                 L_Sp := L_Sp - 1;
                                 Slow := False;
                              end if;
                           elsif A.P < 2**63 and then Y > 0.0 and then X < 2.0**53 and then Y < 2.0**53 then
                              declare
                                 XI : constant Long_Long_Integer := Long_Long_Integer (Long_Float'Truncation (X));
                                 YI : constant Long_Long_Integer := Long_Long_Integer (Long_Float'Truncation (Y));
                              begin
                                 if Long_Float (XI) = X and then Long_Float (YI) = Y then
                                    A.P := To_Bits (Long_Float (XI mod YI));
                                    L_Sp := L_Sp - 1;
                                    Slow := False;
                                 end if;
                              end;
                           end if;
                        end;
                     end if;
                  end;
               when Load_Two_Locals =>
                  Push_Copy (Stack (L_Base + I.A));
                  Push_Copy (Stack (L_Base + Code (L_PC).A));
                  L_PC := L_PC + 1;
               when Put_Load_Local =>
                  Copy (Stack (L_Base + I.A), Stack (L_Sp));
                  Copy (Stack (L_Sp), Stack (L_Base + Code (L_PC).A));
                  L_PC := L_PC + 1;
               when Clear_Local =>
                  Copy (Stack (L_Base + I.A), Empty_Value);
                  L_PC := L_PC + 1;
               when Load_Local_Number =>
                  Push_Copy (Stack (L_Base + I.A));
                  L_Sp := L_Sp + 1;
                  Stack (L_Sp).Kind := Number_Value;
                  Stack (L_Sp).P := Consts (Code (L_PC).A);
                  L_PC := L_PC + 1;
               when Inc_Local =>
                  if Stack (L_Base + I.A).Kind = Number_Value then
                     Stack (L_Base + I.A).P := To_Bits (To_LF (Stack (L_Base + I.A).P) + 1.0);
                     L_PC := L_PC + 2;
                  else
                     Push_Copy (Stack (L_Base + I.A));   --  then the Inc and the Put_Local, as written
                  end if;
               when Load_Checked_Ctx =>
                  declare
                     C : Context_Id := Ctx;
                  begin
                     for K in 1 .. I.A loop
                        C := H.Contexts (C).Parent;
                     end loop;
                     Push_Copy (H.Slots (H.Contexts (C).Slots + I.B));
                     if Stack (L_Sp).Kind /= Empty then
                        L_PC := L_PC + 1;                --  the Check_Ctx has nothing to say
                     end if;
                  end;
               when Inc | Dec =>
                  if Stack (L_Sp).Kind = Number_Value then
                     Stack (L_Sp).P := To_Bits (To_LF (Stack (L_Sp).P) + (if I.Code = Inc then 1.0 else -1.0));
                  else
                     Slow := True;
                  end if;
               when To_Numeric =>
                  Slow := Stack (L_Sp).Kind /= Number_Value;
               when Jump =>
                  if Jit_On and then I.A < L_PC then
                     Jit.Warm (Frames (Fr).Func);
                  end if;
                  L_PC := I.A;
               when Jump_If_False =>
                  L_Sp := L_Sp - 1;
                  if not Truth (Stack (L_Sp + 1)) then
                     L_PC := I.A;
                  end if;
               when Jump_If_True =>
                  L_Sp := L_Sp - 1;
                  if Truth (Stack (L_Sp + 1)) then
                     if Jit_On and then I.A < L_PC then
                        Jit.Warm (Frames (Fr).Func);
                     end if;
                     L_PC := I.A;
                  end if;
               when Jump_If_False_Keep | Jump_If_True_Keep =>
                  if Truth (Stack (L_Sp)) = (I.Code = Jump_If_True_Keep) then
                     L_PC := I.A;
                  else
                     L_Sp := L_Sp - 1;
                  end if;
               when Jump_If_Not_Nullish_Keep =>
                  if Stack (L_Sp).Kind in Undefined | Null_Kind | Empty then
                     L_Sp := L_Sp - 1;
                  else
                     L_PC := I.A;
                  end if;
               when Jump_If_Nullish =>
                  if Stack (L_Sp).Kind in Undefined | Null_Kind | Empty then
                     L_Sp := L_Sp - I.C;
                     Copy (Stack (L_Sp), Undefined_Value);
                     L_PC := I.A;
                  end if;
               when Jump_If_Not_Empty =>
                  if Stack (L_Sp).Kind in Undefined | Empty then
                     L_Sp := L_Sp - 1;
                  else
                     L_PC := I.A;
                  end if;
               when Load_Global =>
                  declare
                     Cc : Cache renames Caches (I.C);
                     G  : Object renames H.Objects (Global);
                  begin
                     if Cc.Shape = G.Shape and then Cc.Shape /= 0 and then H.Slots (G.Slots + Cc.Slot).Kind /= Empty
                     then
                        Push_Copy (H.Slots (G.Slots + Cc.Slot));
                     else
                        Slow := True;
                     end if;
                  end;
               when Get_Named | Get_Named_Keep =>
                  declare
                     V  : constant Value := Stack (L_Sp);
                     Cc : Cache renames Caches (I.C);
                     At_Slot : Slot_Index := 0;     --  where the value is, when the cache knows
                     Is_Length : Boolean := False;
                     Len : Natural := 0;
                  begin
                     if V.Kind = Object_Value then
                        declare
                           X : Object renames H.Objects (Oid (V));
                        begin
                           if Cc.Shape = X.Shape then
                              case Cc.Place is
                                 when In_Own =>
                                    At_Slot := X.Slots + Cc.Slot;
                                 when In_Proto =>
                                    if Cc.Epoch = H.Proto_Epoch then
                                       At_Slot := H.Objects (Cc.Holder).Slots + Cc.Slot;
                                    end if;
                                 when In_Binding =>
                                    if Cc.Holder = Oid (V) then
                                       At_Slot := Cc.Slot;
                                    end if;
                                 when In_String_Proto =>
                                    null;
                              end case;
                           elsif I.A = A_Length and then X.Class = Array_Object then
                              Is_Length := True;
                              Len := X.Length;
                           end if;
                        end;
                     elsif V.Kind = String_Value then
                        if I.A = A_Length then
                           Is_Length := True;
                           Len := Length (H.all, Sid (V));
                        elsif Cc.Place = In_String_Proto and then Cc.Epoch = H.Proto_Epoch then
                           At_Slot := H.Objects (Cc.Holder).Slots + Cc.Slot;
                        end if;
                     end if;
                     if At_Slot /= 0 and then H.Slots (At_Slot).Kind /= Empty then
                        if I.Code = Get_Named_Keep then
                           L_Sp := L_Sp + 1;
                        end if;
                        Copy (Stack (L_Sp), H.Slots (At_Slot));
                     elsif Is_Length then
                        if I.Code = Get_Named_Keep then
                           L_Sp := L_Sp + 1;
                        end if;
                        Set_Num (Stack (L_Sp), Long_Float (Len));
                     else
                        Slow := True;
                     end if;
                  end;
               when Set_Named =>
                  declare
                     T : constant Value := Stack (L_Sp - 1);
                  begin
                     Slow := True;
                     if T.Kind = Object_Value then
                        declare
                           X  : Object renames H.Objects (Oid (T));
                           Cc : Cache renames Caches (I.C);
                        begin
                           if Cc.Shape = X.Shape and then H.Slots (X.Slots + Cc.Slot).Kind /= Empty then
                              Copy (H.Slots (X.Slots + Cc.Slot), Stack (L_Sp));
                              Slow := False;
                           elsif Cc.Add_Shape = X.Shape and then Cc.Epoch = H.Proto_Epoch
                             and then X.Class = Ordinary and then X.Extensible and then X.Root = 0
                           then
                              declare
                                 N : constant Natural := H.Shapes (Cc.Next).Slot;
                              begin
                                 if N < X.Capacity then
                                    Copy (H.Slots (X.Slots + N), Stack (L_Sp));
                                    X.Shape := Cc.Next;
                                    Slow := False;
                                 else
                                    Add_Shaped (H.all, Oid (T), Cc.Next, Stack (L_Sp));
                                    Slow := H.Full;    --  then the slow way reports it
                                 end if;
                              end;
                           end if;
                           if not Slow then
                              Copy (Stack (L_Sp - 1), Stack (L_Sp));
                              L_Sp := L_Sp - 1;
                           end if;
                        end;
                     end if;
                  end;
               when Define_Named =>
                  Slow := True;
                  if I.C /= 0 then
                     declare
                        X  : Object renames H.Objects (Oid (Stack (L_Sp - 1)));
                        Cc : Cache renames Caches (I.C);
                     begin
                        if Cc.Add_Shape = X.Shape and then X.Root = 0 then
                           declare
                              N : constant Natural := H.Shapes (Cc.Next).Slot;
                           begin
                              if N < X.Capacity then
                                 Copy (H.Slots (X.Slots + N), Stack (L_Sp));
                                 X.Shape := Cc.Next;
                                 L_Sp := L_Sp - 1;
                                 Slow := False;
                              end if;
                           end;
                        end if;
                     end;
                  end if;
               when Get_Keyed =>
                  declare
                     V : constant Value := Stack (L_Sp - 1);
                     K : constant Value := Stack (L_Sp);
                  begin
                     Slow := True;
                     if V.Kind = Object_Value and then K.Kind = Number_Value
                       and then H.Objects (Oid (V)).Class = Array_Object
                     then
                        declare
                           X : constant Long_Float := To_LF (K.P);
                           O : Object renames H.Objects (Oid (V));
                        begin
                           if X >= 0.0 and then X < Long_Float (O.Length) then
                              declare
                                 N : constant Natural := Natural (Long_Float'Truncation (X));
                              begin
                                 if Long_Float (N) = X and then H.Slots (O.Elements + N).Kind /= Empty then
                                    L_Sp := L_Sp - 1;
                                    Copy (Stack (L_Sp), H.Slots (O.Elements + N));
                                    Slow := False;
                                 end if;
                              end;
                           end if;
                        end;
                     elsif V.Kind = String_Value and then K.Kind = Number_Value then
                        declare
                           X : constant Long_Float := To_LF (K.P);
                           S : constant String_Id := Sid (V);
                        begin
                           if X >= 0.0 and then X < Long_Float (Length (H.all, S)) then
                              declare
                                 N : constant Natural := Natural (Long_Float'Truncation (X));
                              begin
                                 if Long_Float (N) = X then
                                    L_Sp := L_Sp - 1;
                                    Copy (Stack (L_Sp), Str (Unit_String (H.Units (H.Strings (S).First + N))));
                                    Slow := False;
                                 end if;
                              end;
                           end if;
                        end;
                     end if;
                  end;
               when Set_Keyed =>
                  declare
                     V : constant Value := Stack (L_Sp - 2);
                     K : constant Value := Stack (L_Sp - 1);
                  begin
                     Slow := True;
                     if V.Kind = Object_Value and then K.Kind = Number_Value then
                        declare
                           X : constant Long_Float := To_LF (K.P);
                           O : Object renames H.Objects (Oid (V));
                        begin
                           if O.Class = Array_Object and then O.Extensible and then not O.Index_Props
                             and then X >= 0.0 and then X < Long_Float (O.Length)
                           then
                              declare
                                 N : constant Natural := Natural (Long_Float'Truncation (X));
                              begin
                                 if Long_Float (N) = X then
                                    Copy (H.Slots (O.Elements + N), Stack (L_Sp));
                                    Copy (Stack (L_Sp - 2), Stack (L_Sp));
                                    L_Sp := L_Sp - 2;
                                    Slow := False;
                                 end if;
                              end;
                           end if;
                        end;
                     end if;
                  end;
               when Call =>
                  --  A script function whose call only fills registers; any
                  --  other callee goes the general way (Start_Call).
                  declare
                     F_At : constant Natural := L_Sp - I.A - 1;
                     F    : constant Value := Stack (F_At);
                  begin
                     Slow := True;
                     if F.Kind = Object_Value and then H.Objects (Oid (F)).Class = Script_Function
                       and then not H.Objects (Oid (F)).Is_Class and then not H.Due
                     then
                        declare
                           X    : Object renames H.Objects (Oid (F));
                           Info : Function_Info renames Pg.Funcs (X.Code);
                           B    : constant Natural := F_At + 2;
                           C    : Context_Id := X.Context;
                        begin
                           if Info.Plain_Call and then Fr < Max_Frames and then B + Info.Registers + 64 <= Max_Stack
                             and then (Info.Is_Strict or else X.Is_Arrow
                                       or else Stack (F_At + 1).Kind in Object_Value | Undefined | Null_Kind | Empty)
                           then
                              if Info.Ctx_Slots > 0 then
                                 New_Context (H.all, X.Context, Info.Ctx_Slots, C);
                              end if;
                              if Info.Ctx_Slots = 0 or else C /= 0 then
                                 Fr := Fr + 1;
                                 declare
                                    N : Frame renames Frames (Fr);
                                 begin
                                    N.Func := X.Code;
                                    N.Ret_PC := L_PC;
                                    N.Base := B;
                                    N.Result_At := F_At;
                                    N.Callee := Oid (F);
                                    if X.Is_Arrow then
                                       Copy (N.This, X.This_Value);
                                    elsif not Info.Is_Strict
                                      and then Stack (F_At + 1).Kind in Undefined | Null_Kind | Empty
                                    then
                                       N.This := Obj (Global);
                                    else
                                       Copy (N.This, Stack (F_At + 1));
                                    end if;
                                    N.Caller_Ctx := Ctx;
                                    N.Args := 0;
                                    Copy (N.New_Target, Undefined_Value);
                                    N.Construct := False;
                                    N.Gen := 0;
                                 end;
                                 for K in Natural'Min (I.A, Info.Params) .. Info.Registers - 1 loop
                                    Copy (Stack (B + K), Undefined_Value);
                                 end loop;
                                 Ctx := C;
                                 L_Base := B;
                                 L_Sp := B + Info.Registers - 1;
                                 L_PC := Info.First;
                                 Slow := False;
                                 if Jit_On then
                                    Jit.Warm (X.Code);
                                 end if;
                              end if;
                           end if;
                        end;
                     end if;
                  end;
               when Return_Op =>
                  declare
                     F : Frame renames Frames (Fr);
                  begin
                     if F.Construct or else Fr <= Entry_Fr then
                        Slow := True;
                     else
                        Copy (Stack (F.Result_At), Stack (L_Sp));
                        Ctx := F.Caller_Ctx;
                        L_PC := F.Ret_PC;
                        L_Sp := F.Result_At;
                        Fr := Fr - 1;
                        L_Base := Frames (Fr).Base;
                     end if;
                  end;
               when others =>
                  Slow := True;
            end case;
            if Slow then
               PC := L_PC;
               Sp := L_Sp;
               Base := L_Base;
               if H.Due then
                  Safe_Point;
               end if;
               Step (I, Entry_Fr, Leave);
               exit when Leave;
               if Pending then
                  exit when not Catch (Entry_Fr, Floor);
               end if;
               L_PC := PC;
               L_Sp := Sp;
               L_Base := Base;
               if Jit_On and then L_PC = Pg.Funcs (Frames (Fr).Func).First then
                  Jit.Warm (Frames (Fr).Func);      --  a constructor, say
               end if;
            end if;
         end;
      end loop;
   end Execute_Loop;

   procedure Execute_Plain is new Execute_Loop (Jit_On => False);
   procedure Execute_Jit is new Execute_Loop (Jit_On => True);

   procedure Execute (Entry_Fr : Natural; Floor0 : Integer := -1) is
   begin
      if Jit.On then
         Execute_Jit (Entry_Fr, Floor0);
      else
         Execute_Plain (Entry_Fr, Floor0);
      end if;
   end Execute;

   ------------------------------------------------------------------------
   --  Natives
   ------------------------------------------------------------------------

   --  ValidateAndApplyPropertyDescriptor (10.1.6.3), for D an object.
   procedure Define_Own (O : Object_Id; Key : Atom; D : Value; Ok : out Boolean; Throw : Boolean) is
      function Has (Name : String) return Boolean is (Has_Property (Oid (D), Atom_Of (Name)));
      procedure Field (Name : String; V : out Value) is
      begin
         Get (D, Atom_Of (Name), V);
      end Field;
      Has_G : constant Boolean := Has ("get");
      Has_S : constant Boolean := Has ("set");
      Has_V : constant Boolean := Has ("value");
      Has_W : constant Boolean := Has ("writable");
      Has_E : constant Boolean := Has ("enumerable");
      Has_C : constant Boolean := Has ("configurable");
      G, S, V, W, En, C : Value := Undefined_Value;
      Slot : Slot_Index;
      E    : Shape_Id;

      procedure Fail (Message : String) is
      begin
         Ok := False;
         if Throw then
            Throw_Type (Message);
         end if;
      end Fail;
   begin
      Ok := True;
      if Has_G then
         Field ("get", G);
      end if;
      if Has_S then
         Field ("set", S);
      end if;
      if Has_V then
         Field ("value", V);
      end if;
      if Has_W then
         Field ("writable", W);
      end if;
      if Has_E then
         Field ("enumerable", En);
      end if;
      if Has_C then
         Field ("configurable", C);
      end if;
      if Pending then
         Ok := False;
         return;
      end if;
      if (Has_G and then G.Kind /= Undefined and then not Is_Callable (G))
        or else (Has_S and then S.Kind /= Undefined and then not Is_Callable (S))
      then
         Throw_Type ("Getter must be a function: " & Atom_Text (Type_Name ((if Has_G then G else S))));
         Ok := False;
         return;
      end if;
      if (Has_G or else Has_S) and then (Has_V or else Has_W) then
         Throw_Type ("Invalid property descriptor. Cannot both specify accessors and a value or writable attribute");
         Ok := False;
         return;
      end if;
      Make_Special (O, Key);
      Find_Own (H.all, O, Key, Slot, E);
      if H.Objects (O).Class in Array_Object | Arguments_Object and then Key = A_Length then
         if H.Objects (O).Frozen then
            Fail ("Cannot redefine property: " & Atom_Text (Key));
         elsif Has_V then
            Set (Obj (O), Key, V, True);
         end if;
         return;
      end if;
      if H.Objects (O).Class in Array_Object | Arguments_Object and then Index_Of_String (Key) >= 0
        and then Slot = 0
      then
         --  An element. One with every attribute true stays an element; any
         --  other becomes a property of its own, its element a hole.
         declare
            At_I   : constant Long_Long_Integer := Index_Of_String (Key);
            I      : constant Natural := Natural (Long_Long_Integer'Min (At_I, Max_Slots));
            Exists : constant Boolean := I < H.Objects (O).Length and then Element (H.all, O, I).Kind /= Empty;
            Acc    : constant Boolean := Has_G or else Has_S;
            New_W  : constant Boolean := (if Acc then False elsif Has_W then To_Boolean (W) else Exists);
            New_E  : constant Boolean := (if Has_E then To_Boolean (En) else Exists);
            New_C  : constant Boolean := (if Has_C then To_Boolean (C) else Exists);
         begin
            if H.Objects (O).Frozen or else (H.Objects (O).Sealed and then Exists and then (Acc or else not New_C)) then
               Fail ("Cannot redefine property: " & Atom_Text (Key));
               return;
            end if;
            if not Exists and then not H.Objects (O).Extensible then
               Fail ("Cannot define property " & Atom_Text (Key) & ", object is not extensible");
               return;
            end if;
            if At_I > Long_Long_Integer (H.Objects (O).Length) + 1_000_000 then
               Out_Of_Memory;            --  (arrays are not sparse)
               return;
            end if;
            if not Acc and then New_W and then New_E and then New_C then
               Set_Element (H.all, O, I, (if Has_V then V elsif Exists then Element (H.all, O, I)
                                          else Undefined_Value));
               return;
            end if;
            declare
               Val : Value := (if Has_V then V elsif Exists then Element (H.all, O, I) else Undefined_Value);
            begin
               if Acc then
                  declare
                     Pair : Object_Id;
                  begin
                     New_Object (H.all, Accessor_Pair, 0, Pair);
                     H.Objects (Pair).Target := (if Is_Callable (G) then Oid (G) else 0);
                     H.Objects (Pair).Home := (if Is_Callable (S) then Oid (S) else 0);
                     Val := Obj (Pair);
                  end;
               end if;
               if I >= H.Objects (O).Length then
                  Set_Length (H.all, O, I + 1);
               else
                  Set_Element (H.all, O, I, Empty_Value);
               end if;
               H.Objects (O).Index_Props := True;
               Add_Own (H.all, O, Key, Val, Enumerable => New_E, Writable => New_W, Configurable => New_C,
                        Accessor => Acc);
            end;
         end;
         return;
      end if;
      if Slot = 0 then
         if not H.Objects (O).Extensible then
            Fail ("Cannot define property " & Atom_Text (Key) & ", object is not extensible");
            return;
         end if;
         declare
            Acc : constant Boolean := Has_G or else Has_S;
            Val : Value := V;
         begin
            if Acc then
               declare
                  Pair : Object_Id;
               begin
                  New_Object (H.all, Accessor_Pair, 0, Pair);
                  H.Objects (Pair).Target := (if Is_Callable (G) then Oid (G) else 0);
                  H.Objects (Pair).Home := (if Is_Callable (S) then Oid (S) else 0);
                  Val := Obj (Pair);
               end;
            end if;
            Add_Own (H.all, O, Key, Val, Enumerable => To_Boolean (En), Writable => To_Boolean (W),
                     Configurable => To_Boolean (C), Accessor => Acc);
         end;
         return;
      end if;
      declare
         Old    : constant Shape := H.Shapes (E);
         To_Acc : constant Boolean := (if Has_G or else Has_S then True elsif Has_V or else Has_W then False
                                       else Old.Accessor);
         New_E  : constant Boolean := (if Has_E then To_Boolean (En) else Old.Enumerable);
         New_C  : constant Boolean := (if Has_C then To_Boolean (C) else Old.Configurable);
         New_W  : constant Boolean := (if To_Acc then False elsif Has_W then To_Boolean (W)
                                       elsif Old.Accessor then False else Old.Writable);
      begin
         if not Old.Configurable then
            if New_C or else New_E /= Old.Enumerable or else To_Acc /= Old.Accessor
              or else (not Old.Accessor and then not Old.Writable
                       and then (New_W or else (Has_V and then not Same_Value (V, H.Slots (Slot)))))
              or else (Old.Accessor and then
                         ((Has_G and then (if Is_Callable (G) then Oid (G) else 0)
                                           /= H.Objects (Oid (H.Slots (Slot))).Target)
                          or else (Has_S and then (if Is_Callable (S) then Oid (S) else 0)
                                                  /= H.Objects (Oid (H.Slots (Slot))).Home)))
            then
               Fail ("Cannot redefine property: " & Atom_Text (Key));
               return;
            end if;
         end if;
         if To_Acc then
            declare
               Pair : Object_Id;
            begin
               if Old.Accessor then
                  Pair := Oid (H.Slots (Slot));
               else
                  New_Object (H.all, Accessor_Pair, 0, Pair);
               end if;
               if Has_G then
                  H.Objects (Pair).Target := (if Is_Callable (G) then Oid (G) else 0);
               end if;
               if Has_S then
                  H.Objects (Pair).Home := (if Is_Callable (S) then Oid (S) else 0);
               end if;
               H.Slots (Slot) := Obj (Pair);
            end;
         elsif Has_V then
            H.Slots (Slot) := V;
         elsif Old.Accessor then
            H.Slots (Slot) := Undefined_Value;
         end if;
         if New_E /= Old.Enumerable or else New_C /= Old.Configurable or else New_W /= Old.Writable
           or else To_Acc /= Old.Accessor
         then
            Set_Attributes (H.all, O, Key, New_E, New_W, New_C, To_Acc);
         end if;
      end;
   end Define_Own;

   --  An own property's descriptor object, or undefined.
   procedure Descriptor (V : Value; Key : Atom; R : out Value) is
      D : Object_Id;

      procedure Data (X : Value; W, En, C : Boolean) is
      begin
         New_Object (H.all, Ordinary, Object_Proto, D);
         Put (D, A_Value, X);
         Put (D, Atom_Of ("writable"), Bool (W));
         Put (D, Atom_Of ("enumerable"), Bool (En));
         Put (D, Atom_Of ("configurable"), Bool (C));
         R := Obj (D);
      end Data;
   begin
      R := Undefined_Value;
      if V.Kind = String_Value then
         declare
            I : constant Long_Long_Integer := Index_Of_String (Key);
            L : constant Natural := Length (H.all, Sid (V));
         begin
            if Key = A_Length then
               Data (Int_Value (Long_Long_Integer (L)), False, False, False);
            elsif I >= 0 and then I < Long_Long_Integer (L) then
               Data (New_Units ([1 => Unit (H.all, Sid (V), Natural (I) + 1)]), False, True, False);
            end if;
         end;
         return;
      end if;
      if V.Kind /= Object_Value then
         return;
      end if;
      declare
         O    : constant Object_Id := Oid (V);
         X    : constant Object := H.Objects (O);
         Slot : Slot_Index;
         E    : Shape_Id;
         Idx  : constant Long_Long_Integer := Index_Of_String (Key);
      begin
         if X.Class in Array_Object | Arguments_Object then
            if Key = A_Length then
               Data (Int_Value (Long_Long_Integer (X.Length)), not X.Frozen, False, False);
               return;
            elsif Idx >= 0 and then Idx < Long_Long_Integer (X.Length)
              and then Element (H.all, O, Natural (Idx)).Kind /= Empty
            then
               Data (Element (H.all, O, Natural (Idx)), not X.Frozen, True, not (X.Frozen or else X.Sealed));
               return;
            end if;   --  else a property of its own, below (one with attributes), or none
         end if;
         Find_Own (H.all, O, Key, Slot, E);
         if Slot /= 0 and then H.Slots (Slot).Kind /= Empty then
            if H.Shapes (E).Accessor then
               declare
                  Pair : constant Object_Id := Oid (H.Slots (Slot));
               begin
                  New_Object (H.all, Ordinary, Object_Proto, D);
                  Put (D, Atom_Of ("get"), (if H.Objects (Pair).Target /= 0 then Obj (H.Objects (Pair).Target)
                                             else Undefined_Value));
                  Put (D, Atom_Of ("set"), (if H.Objects (Pair).Home /= 0 then Obj (H.Objects (Pair).Home)
                                             else Undefined_Value));
                  Put (D, Atom_Of ("enumerable"), Bool (H.Shapes (E).Enumerable));
                  Put (D, Atom_Of ("configurable"), Bool (H.Shapes (E).Configurable));
                  R := Obj (D);
               end;
            else
               Data (H.Slots (Slot), H.Shapes (E).Writable, H.Shapes (E).Enumerable, H.Shapes (E).Configurable);
            end if;
            return;
         end if;
         --  A function's own specials (made lazily).
         if X.Class in Script_Function | Native_Function | Bound_Function
           and then (Key = A_Name or else Key = A_Length or else Key = A_Prototype)
         then
            declare
               PV    : Value;
               Found : Boolean;
            begin
               Get_Own (O, Key, V, PV, Found);
               if Found then
                  Find_Own (H.all, O, Key, Slot, E);
                  if Slot /= 0 then
                     Data (PV, H.Shapes (E).Writable, H.Shapes (E).Enumerable, H.Shapes (E).Configurable);
                  else
                     Data (PV, Key = A_Prototype, False, Key /= A_Prototype);
                  end if;
               end if;
            end;
         end if;
      end;
   end Descriptor;

   procedure Date_Native
     (Id : Native_Id; This : Value; First : Natural; Argc : Natural; Construct : Boolean; R : out Value)
   is separate;

   function New_String_Id (T : String) return String_Id is (Sid (New_String (T)));

   --  The prototype a native constructor's object gets (new.target's).
   function Proto_Of_Target (Default : Object_Id) return Object_Id is
      P : Value;
   begin
      if Native_New_Target.Kind = Object_Value then
         Get (Native_New_Target, A_Prototype, P);
         if P.Kind = Object_Value then
            return Oid (P);
         end if;
      end if;
      return Default;
   end Proto_Of_Target;

   --  RegExpCreate: compile Src with flags FS; a SyntaxError if it fails.
   procedure New_RegExp (Src, FS : String_Id; Proto : Object_Id; R : out Value; Cached : Boolean := False) is
      use Interpres.Regex;
      F   : Flag_Set;
      Ok  : Boolean;
      P   : Pattern_Access;
      Msg : String (1 .. 100);
      L   : Natural;
      O   : Object_Id;
      Idx : Natural := 0;
      Is_Atom_Pair : constant Boolean := Cached;
      Slot : constant Natural := Natural ((Unsigned_64 (Src) * 31 + Unsigned_64 (FS)) mod Regex_Cache_Size);
   begin
      R := Undefined_Value;
      if Is_Atom_Pair and then Regex_Cache (Slot).Index /= 0 and then Regex_Cache (Slot).Src = Src
        and then Regex_Cache (Slot).Flags = FS
      then
         Idx := Regex_Cache (Slot).Index;
      else
         Parse_Flags (Units (FS), F, Ok);
         if not Ok then
            Throw_Value (Make_Error (Syntax_Error_Proto, "Invalid flags supplied to RegExp constructor '"
                                     & To_UTF8 (H.all, FS) & "'"));
            return;
         end if;
         Compile (Units (Src), F, P, Msg, L);
         if P = null then
            Throw_Value (Make_Error (Syntax_Error_Proto, "Invalid regular expression: /" & To_UTF8 (H.all, Src)
                                     & "/" & To_UTF8 (H.all, FS) & ": " & Msg (1 .. L)));
            return;
         end if;
         Idx := Regex_Next + 1;
         while Idx <= Regex_Count and then Regexes (Idx) /= null loop
            Idx := Idx + 1;
         end loop;
         if Idx > Max_Regexes then
            Throw_Range ("Too many regular expressions");
            return;
         end if;
         Regex_Next := Idx;
         Regex_Count := Natural'Max (Regex_Count, Idx);
         Regexes (Idx) := P;
         Regex_Used := Regex_Used + 1;
         if Regex_Used > Regex_Limit then
            H.Due := True;
         end if;
         if Is_Atom_Pair then
            Regex_Cache (Slot) := (Src, FS, Idx);
         end if;
      end if;
      New_Object (H.all, RegExp_Object, Proto, O);
      H.Objects (O).Code := Idx;
      H.Objects (O).This_Value := Str (Src);
      Put (O, A_Last_Index, Int_Value (0), Enumerable => False);
      R := Obj (O);
   end New_RegExp;

   procedure Regexp_Native
     (Id0 : Native_Id; This0 : Value; First : Natural; Argc : Natural; Construct : Boolean; R : out Value)
   is separate;

   function Read_File (Path : String) return Text_Access;

   procedure Call_Native
     (Id : Native_Id; This : Value; First : Natural; Argc : Natural; Construct : Boolean; R : out Value)
   is separate;

   procedure Install_Globals is separate;

   ------------------------------------------------------------------------
   --  Run
   ------------------------------------------------------------------------

   function C_Calloc (Count, Size : System.Storage_Elements.Storage_Count) return System.Address
   with Import, Convention => C, External_Name => "calloc";
   function To_Store is new Ada.Unchecked_Conversion (System.Address, Store_Access);

   --  The limits of the machine's stack (Linux: RLIMIT_STACK is 3).
   type Limits is record
      Soft, Hard : Unsigned_64;
   end record with Convention => C;
   function Get_Limits (Resource : Integer; L : access Limits) return Integer
   with Import, Convention => C, External_Name => "getrlimit";
   function Set_Limits (Resource : Integer; L : access Limits) return Integer
   with Import, Convention => C, External_Name => "setrlimit";

   --  Let the stack grow to 64 MB where the system allows it (it grows only
   --  as it is used), and nest calls in the upper three quarters of it.
   procedure Set_Stack_Floor is
      Want : constant := 64 * 2**20;
      L    : aliased Limits := (0, 0);
      Size : Unsigned_64 := 8 * 2**20;
   begin
      if Get_Limits (3, L'Access) = 0 then
         Size := Unsigned_64'Min (L.Soft, Want);
         if L.Soft < Want and then L.Soft < L.Hard then
            L.Soft := Unsigned_64'Min (L.Hard, Want);
            if Set_Limits (3, L'Access) = 0 then
               Size := L.Soft;
            end if;
         end if;
      end if;
      Stack_Floor := System.Storage_Elements.To_Integer
        (System.Storage_Elements."-" (Native_Stack, System.Storage_Elements.Storage_Offset (Size / 4 * 3)));
   end Set_Stack_Floor;

   procedure Start_Engine is
   begin
      Set_Stack_Floor;
      if H = null then
         --  Fresh zeroed pages from the system, touched only as they are used.
         H := To_Store (C_Calloc (1, Store'Max_Size_In_Storage_Elements));
         if H = null then
            raise Storage_Error;
         end if;
         Pg := new Interpres.Compiler.Program;
         Caches := new Cache_Table;
         Reset (H.all, Zeroed => True);
      else
         Reset (H.all);
      end if;
      Pg.Code_Count := 0;
      Pg.Func_Count := 0;
      Pg.Const_Count := 0;
      Pg.Cache_Count := 0;
      Pending := False;
      Fatal := False;
      Handler_Top := 0;
      Symbol_Count := 0;
      Module_Count := 0;
      Gen_Count := 0;
      Gen_Free_Top := 0;
      Job_Head := 1;
      Job_Tail := 0;
      Unhandled_Count := 0;
      Timer_Count := 0;
      Timer_Seq := 0;
      Virtual_Now := 0.0;
      Current_Module := 0;
      Small_Strings := [others => 0];
      Unit_Strings := [others => 0];
      Metas := [others => 0];
      H.Permanent := True;
      Install_Globals;
      H.Permanent := False;
      Jit.Start;
      Start_Collector;
   end Start_Engine;

   --  Parse and compile S (appending to the program); Main is its code.
   procedure Load
     (S : Text; Module : Boolean; Main : out Natural; Status : out Run_Status; Message : out String;
      Last : out Natural; Where : String := "")
   is
      T    : constant Tree_Access := new Tree (Natural'Min (Max_Nodes, 2 * S'Length + 64));
      Root : Node_Id;
      PR   : Interpres.Parser.Result;
      CS   : Interpres.Compiler.Compile_Status;
      At_P : Natural;
      Why  : String (1 .. 200);
      WL   : Natural;
      First_Cache : constant Natural := Pg.Cache_Count + 1;
      First_Code  : constant Natural := Pg.Code_Count + 1;
      use type Interpres.Parser.Parse_Status;
      use type Interpres.Compiler.Compile_Status;

      procedure Say (M : String) is
      begin
         Last := Natural'Min (M'Length, Message'Length);
         Message (Message'First .. Message'First + Last - 1) := M (M'First .. M'First + Last - 1);
      end Say;
   begin
      Status := Completed;
      Main := 0;
      Last := 0;
      Interpres.Parser.Parse (S, T.all, Root, PR,
                              (if Module then Interpres.Parser.Module else Interpres.Parser.Script));
      if PR.Status /= Interpres.Parser.Ok then
         Status := Syntax_Error;
         Say ("SyntaxError" & Where & " at byte" & Positive'Image (PR.At_Pos) & ": "
              & Interpres.Parser.Parse_Status'Image (PR.Status));
         return;
      end if;
      --  The atoms the code names are in its instructions: they stay.
      H.Permanent := True;
      Interpres.Compiler.Compile (S, T.all, Root, H.all, Pg.all, CS, At_P, Why, WL, Module);
      H.Permanent := False;
      if CS /= Interpres.Compiler.Ok then
         Status := (if CS = Interpres.Compiler.Unsupported then Unsupported else Syntax_Error);
         Say (Why (1 .. WL) & Where & " (at byte" & Natural'Image (At_P) & ")");
         return;
      end if;
      Main := Pg.Main;
      for K in First_Cache .. Pg.Cache_Count loop
         Caches (K) := (others => <>);
      end loop;
      if not Isolated and then Ada.Environment_Variables.Exists ("INTERPRES_DUMP") then
         for K in First_Code .. Pg.Code_Count loop
            Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Natural'Image (K) & " " & Op'Image (Pg.Code (K).Code)
                                  & Integer'Image (Pg.Code (K).A) & Integer'Image (Pg.Code (K).B)
                                  & Natural'Image (Pg.Code (K).C));
         end loop;
      end if;
   end Load;

   --  Call the compiled function Main with This, at the top (no frame below).
   procedure Run_Main (Main : Natural; This : Value) is
      Entered : Boolean;
      O       : Object_Id;
   begin
      Frames (0) := (others => <>);
      New_Object (H.all, Script_Function, Function_Proto, O);
      H.Objects (O).Code := Main;
      Stack (1) := Obj (O);
      Stack (2) := This;
      Sp := 2;
      Fr := 0;
      PC := 0;
      Ctx := 0;
      Start_Call (1, 0, False, Undefined_Value, Entered);
      if Entered then
         Execute (Fr);
      end if;
      Ada.Text_IO.Flush;
   end Run_Main;

   --  What stopped the run, if anything did.
   procedure Report (Status : in out Run_Status; Message : in out String; Last : in out Natural) is
      procedure Say (M : String) is
      begin
         Last := Natural'Min (M'Length, Message'Length);
         Message (Message'First .. Message'First + Last - 1) := M (M'First .. M'First + Last - 1);
      end Say;
   begin
      if Fatal then
         Status := Fatal_Status;
         Say ((if Fatal_Status = Out_Of_Memory then "out of memory" & Full_Table else "too deep"));
      elsif Pending then
         Status := Uncaught;
         declare
            V       : constant Value := Exc;
            Text_Of : String_Id;
         begin
            Pending := False;
            if V.Kind = Object_Value and then H.Objects (Oid (V)).Class = Error_Object then
               declare
                  N, M   : Value;
                  SN, SM : String_Id;
               begin
                  Get (V, A_Name, N);
                  Get (V, A_Message, M);
                  To_String (N, SN);
                  To_String (M, SM);
                  Pending := False;
                  Say ("Uncaught " & To_UTF8 (H.all, SN)
                       & (if Length (H.all, SM) > 0 then ": " & To_UTF8 (H.all, SM) else ""));
               end;
            else
               if V.Kind = Symbol_Value then
                  Say ("Uncaught " & Symbol_Text (Natural (V.P)));
                  return;
               end if;
               To_String (V, Text_Of);
               Pending := False;
               Say ("Uncaught " & To_UTF8 (H.all, Text_Of));
            end if;
         end;
      end if;
   end Report;

   --  A rejection nothing handled, once everything has run.
   procedure Report_Unhandled (Status : in out Run_Status; Message : in out String; Last : in out Natural) is
   begin
      if Status /= Completed then
         return;
      end if;
      for K in 1 .. Unhandled_Count loop
         if H.Objects (Unhandled (K)).Home = 0 then
            Pending := True;
            Exc := H.Objects (Unhandled (K)).This_Value;
            Report (Status, Message, Last);
            return;
         end if;
      end loop;
   end Report_Unhandled;

   --  A check failed in the engine, or the machine's stack ran out: the run
   --  is over, and the next one starts with new tables.
   procedure Broken (E : Ada.Exceptions.Exception_Occurrence; Status : out Run_Status; Message : out String;
                     Last : out Natural)
   is
      use type Ada.Exceptions.Exception_Id;
      Stack_Out : constant Boolean := Ada.Exceptions.Exception_Identity (E) = Storage_Error'Identity;
      Heap_Out  : constant Boolean := H /= null and then (Fatal or else H.Full);
      Why       : constant String :=
        (if Heap_Out then "out of memory" & Full_Table
         elsif Stack_Out then "out of memory (stack)"
         else "internal error: " & Ada.Exceptions.Exception_Message (E));
   begin
      Status := (if Heap_Out or else Stack_Out then Out_Of_Memory else Internal_Error);
      Message := [others => ' '];
      Last := Natural'Min (Why'Length, Message'Length);
      Message (Message'First .. Message'First + Last - 1) := Why (Why'First .. Why'First + Last - 1);
      H := null;
   end Broken;

   procedure Run (S : Text; Status : out Run_Status; Message : out String; Last : out Natural) is
      Main : Natural;
      Here : aliased Unsigned_64;
   begin
      Native_Stack := Here'Address;
      Message := [others => ' '];
      Last := 0;
      Start_Engine;
      Load (S, False, Main, Status, Message, Last);
      if Status /= Completed then
         return;
      end if;
      Run_Main (Main, Obj (Global));
      if not Pending and then not Fatal then
         Run_Event_Loop;
      end if;
      Report (Status, Message, Last);
      Report_Unhandled (Status, Message, Last);
   exception
      when E : Storage_Error | Constraint_Error | Program_Error => Broken (E, Status, Message, Last);
   end Run;

   function Read_File (Path : String) return Text_Access is
      use Ada.Streams.Stream_IO;
      F : File_Type;
   begin
      if Isolated then
         return null;
      end if;
      Open (F, In_File, Path);
      declare
         N : constant Natural := Natural (Size (F));
         S : constant Text_Access := new Text (1 .. N);
         subtype Buf is Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (N));
         B   : Buf;
         Got : Ada.Streams.Stream_Element_Offset;
      begin
         if N > 0 then
            Read (F, B, Got);
            for K in 1 .. N loop
               S (K) := Interpres.Byte (B (Ada.Streams.Stream_Element_Offset (K)));
            end loop;
         end if;
         Close (F);
         return S;
      end;
   exception
      when others =>
         return null;
   end Read_File;

   --  Module evaluation: the state of the load in progress.
   Mod_Status  : Run_Status := Completed;
   Mod_Message : String (1 .. 400);
   Mod_Last    : Natural := 0;

   procedure Mod_Say (M : String) is
   begin
      Mod_Last := Natural'Min (M'Length, Mod_Message'Length);
      Mod_Message (1 .. Mod_Last) := M (M'First .. M'First + Mod_Last - 1);
   end Mod_Say;

   function Add_Module (P : String) return Natural is
      NS : Object_Id;
   begin
      if Module_Count = Max_Modules then
         return 0;
      end if;
      Module_Count := Module_Count + 1;
      New_Object (H.all, Ordinary, 0, NS);
      Modules (Module_Count) := (Path => new String'(P), NS => NS, State => 0, Src => null);
      return Module_Count;
   end Add_Module;

   --  The specifiers a module's source imports from, at its top level.
   procedure Evaluate (M : Natural; Nested : Boolean := False) is
      S      : constant Text_Access := Read_File (Modules (M).Path.all);
      Main   : Natural;
      Result : Value := Undefined_Value;
   begin
      Modules (M).State := 1;
      if S = null then
         Mod_Status := Syntax_Error;
         Mod_Say ("Cannot find module '" & Modules (M).Path.all & "'");
         return;
      end if;
      Modules (M).Src := S;
      --  Its imports first: a light parse for the specifiers.
      declare
         T    : constant Tree_Access := new Tree (Natural'Min (Max_Nodes, 2 * S'Length + 64));
         Root : Node_Id;
         PR   : Interpres.Parser.Result;
         E    : Node_Id;
         use type Interpres.Parser.Parse_Status;
      begin
         Interpres.Parser.Parse (S.all, T.all, Root, PR, Interpres.Parser.Module);
         if PR.Status /= Interpres.Parser.Ok then
            Mod_Status := Syntax_Error;
            Mod_Say ("SyntaxError in " & Modules (M).Path.all & " at byte" & Positive'Image (PR.At_Pos) & ": "
                 & Interpres.Parser.Parse_Status'Image (PR.Status));
            return;
         end if;
         E := T.Nodes (Root).A;
         while E /= 0 loop
            declare
               X  : constant Node := T.Nodes (E);
               SN : constant Node_Id :=
                 (case X.Kind is
                     when Import_Declaration | Export_Named | Export_All => X.C,
                     when others => 0);
            begin
               if SN /= 0 then
                  declare
                     N    : constant Node := T.Nodes (SN);
                     Spec : String (1 .. Natural'Max (0, N.Last - N.First - 1));
                     D    : Natural;
                  begin
                     for K in Spec'Range loop
                        Spec (K) := Character'Val (S (N.First + K));
                     end loop;
                     declare
                        P : constant String := Resolve_Path (Spec, M);
                     begin
                        D := Module_Index (P);
                        if D = 0 then
                           D := Add_Module (P);
                           if D = 0 then
                              Mod_Status := Out_Of_Memory;
                              Mod_Say ("too many modules");
                              return;
                           end if;
                           Evaluate (D, Nested);
                           if Mod_Status /= Completed or else Pending then
                              return;
                           end if;
                        end if;
                     end;
                  end;
               end if;
            end;
            E := T.Nodes (E).Next;
         end loop;
      end;
      declare
         First_Code : constant Natural := Pg.Code_Count + 1;
      begin
         Load (S.all, True, Main, Mod_Status, Mod_Message, Mod_Last, " in " & Modules (M).Path.all);
         if Mod_Status /= Completed then
            return;
         end if;
         --  import () and import.meta know their module.
         for K in First_Code .. Pg.Code_Count loop
            if Pg.Code (K).Code in Dynamic_Import | Import_Meta then
               Pg.Code (K).B := M;
            end if;
         end loop;
      end;
      Current_Module := M;
      if Nested then
         --  Inside a running program (import ()): a call on top of the stack.
         declare
            O : Object_Id;
         begin
            New_Object (H.all, Script_Function, Function_Proto, O);
            H.Objects (O).Code := Main;
            Call_Value (Obj (O), Undefined_Value, No_Args, Result);
            if Pending or else Fatal then
               return;
            end if;
         end;
      else
         Run_Main (Main, Undefined_Value);
         Result := Stack (1);
      end if;
      --  A top-level await: the loop runs until the module's promise settles.
      if not Pending and then not Fatal and then Pg.Funcs (Main).Is_Async and then Result.Kind = Object_Value
        and then H.Objects (Oid (Result)).Class = Promise_Object
      then
         declare
            P : constant Object_Id := Oid (Result);
         begin
            Run_Event_Loop (P);
            if not Pending and then not Fatal then
               case H.Objects (P).Native is
                  when 2 =>
                     H.Objects (P).Home := 1;   --  handled: it is reported as the module's error
                     Throw_Value (H.Objects (P).This_Value);
                  when 0 =>
                     Mod_Status := Uncaught;
                     Mod_Say ("Warning: Detected unsettled top-level await in " & Modules (M).Path.all);
                     return;
                  when others =>
                     null;
               end case;
            end if;
         end;
      end if;
      Sort_Keys (H.all, Modules (M).NS);
      H.Objects (Modules (M).NS).Extensible := False;
      Modules (M).State := 2;
      if not Nested then
         Report (Mod_Status, Mod_Message, Mod_Last);
      end if;
   end Evaluate;

   --  import (Spec) from module From (16.2.1.8, 13.3.10): a promise of the
   --  module's namespace. The module loads and runs now, with its imports.
   procedure Import_Dynamic (Spec : Value; From : Natural; R : out Value) is
      P     : Object_Id;
      S     : String_Id;
      Saved : constant Natural := Current_Module;
   begin
      New_Promise (P);
      R := Obj (P);
      To_String (Spec, S);
      if Pending then
         declare
            E : constant Value := Exc;
         begin
            Pending := False;
            Reject_Promise (P, E);
         end;
         return;
      end if;
      declare
         Path : constant String := Resolve_Path (To_UTF8 (H.all, S), From);
         M    : Natural := Module_Index (Path);
      begin
         if M = 0 then
            M := Add_Module (Path);
            if M = 0 then
               Reject_Promise (P, Make_Error (Range_Error_Proto, "too many modules"));
               return;
            end if;
            Mod_Status := Completed;
            Evaluate (M, Nested => True);
            Current_Module := Saved;
            if Fatal then
               return;
            end if;
            if Pending then
               declare
                  E : constant Value := Exc;
               begin
                  Pending := False;
                  Reject_Promise (P, E);
               end;
               return;
            end if;
            if Mod_Status /= Completed then
               Reject_Promise (P, Make_Error ((if Mod_Status = Syntax_Error and then
                                                 (Mod_Last < 6 or else Mod_Message (1 .. 6) /= "Cannot")
                                               then Syntax_Error_Proto else Error_Proto),
                                              Mod_Message (1 .. Mod_Last)));
               Mod_Status := Completed;
               return;
            end if;
         end if;
         Resolve_Promise (P, Obj (Modules (M).NS));
      end;
   end Import_Dynamic;

   --  import.meta for module M: made once, with its url, filename and dirname.
   procedure Import_Meta_Of (M : Natural; R : out Value) is
      O : Object_Id;
   begin
      if M = 0 then
         R := Undefined_Value;
         return;
      end if;
      if Metas (M) = 0 then
         declare
            Path : constant String := Modules (M).Path.all;
            Abs_Path : constant String :=
              (if Path'Length > 0 and then Path (Path'First) = '/' then Path
               else Ada.Directories.Current_Directory & "/" & Path);
            Dir : Natural := Abs_Path'First;
         begin
            for K in Abs_Path'Range loop
               if Abs_Path (K) = '/' then
                  Dir := K;
               end if;
            end loop;
            New_Object (H.all, Ordinary, 0, O);
            Put (O, Atom_Of ("url"), New_String ("file://" & Abs_Path));
            Put (O, Atom_Of ("filename"), New_String (Abs_Path));
            Put (O, Atom_Of ("dirname"), New_String (Abs_Path (Abs_Path'First .. Dir - 1)));
            Metas (M) := O;
         end;
      end if;
      R := Obj (Metas (M));
   end Import_Meta_Of;

   procedure Run_Module (Path : String; Lib : String; Status : out Run_Status; Message : out String;
                         Last : out Natural)
   is
      M    : Natural;
      Here : aliased Unsigned_64;

      procedure Finish is
      begin
         Status := Mod_Status;
         Message := [others => ' '];
         Last := Natural'Min (Mod_Last, Message'Length);
         Message (Message'First .. Message'First + Last - 1) := Mod_Message (1 .. Last);
      end Finish;
   begin
      Native_Stack := Here'Address;
      Mod_Message := [others => ' '];
      Mod_Last := 0;
      Mod_Status := Completed;
      Start_Engine;
      Lib_Dir := new String'(Lib);
      --  The host's globals first (URL, TextDecoder, fetch ...), when this
      --  host has them: lib/host/index.js.
      declare
         Host : constant String := Lib & "/host/index.js";
      begin
         if Read_File (Host) /= null then
            M := Add_Module (Host);
            Evaluate (M);
            if Mod_Status /= Completed then
               Finish;
               return;
            end if;
         end if;
      end;
      M := Add_Module (Resolve_Path ((if Path'Length > 0 and then Path (Path'First) /= '/'
                                      and then Path (Path'First) /= '.' then "./" & Path else Path), 0));
      Evaluate (M);
      if Mod_Status = Completed then
         Run_Event_Loop;
         Report (Mod_Status, Mod_Message, Mod_Last);
         Report_Unhandled (Mod_Status, Mod_Message, Mod_Last);
      end if;
      Finish;
   exception
      when E : Storage_Error | Constraint_Error | Program_Error => Broken (E, Status, Message, Last);
   end Run_Module;

   procedure Run_Test (Prelude : Text; Path : String; Module, Strict : Boolean; Status : out Run_Status;
                       Message : out String; Last : out Natural)
   is
      Main : Natural;
      Here : aliased Unsigned_64;

      procedure Run_Script (S : Text) is
         First_Code : constant Natural := Pg.Code_Count + 1;
         M          : Natural;
      begin
         Load (S, False, Main, Status, Message, Last);
         if Status = Completed then
            --  import () looks beside the script. Not the file's own name:
            --  a test may import itself, as a module.
            M := Add_Module (Resolve_Path (Path & "/../(script)", 0));
            for K in First_Code .. Pg.Code_Count loop
               if Pg.Code (K).Code = Dynamic_Import then
                  Pg.Code (K).B := M;
               end if;
            end loop;
            Run_Main (Main, Obj (Global));
            Report (Status, Message, Last);
         end if;
      end Run_Script;

      Use_Strict : constant String := """use strict"";" & Character'Val (10);
      Directive  : Text (1 .. Use_Strict'Length);
   begin
      Native_Stack := Here'Address;
      Message := [others => ' '];
      Last := 0;
      Start_Engine;
      Run_Script (Prelude);
      if Status /= Completed then
         Message := "harness: " & Message (1 .. Message'Last - 9);
         Last := Natural'Min (Last + 9, Message'Last);
         return;
      end if;
      if Module then
         Mod_Message := [others => ' '];
         Mod_Last := 0;
         Mod_Status := Completed;
         Lib_Dir := new String'("");
         Evaluate (Add_Module (Resolve_Path (Path, 0)));
         Status := Mod_Status;
         Last := Natural'Min (Mod_Last, Message'Length);
         Message (1 .. Last) := Mod_Message (1 .. Last);
      else
         for K in Directive'Range loop
            Directive (K) := Character'Pos (Use_Strict (K));
         end loop;
         declare
            File : constant Text_Access := Read_File (Path);
         begin
            Run_Script ((if Strict then Directive & File.all else File.all));
         end;
      end if;
      if Status = Completed then
         Run_Event_Loop;
         Report (Status, Message, Last);
         Report_Unhandled (Status, Message, Last);
      end if;
   exception
      when E : Storage_Error | Constraint_Error | Program_Error => Broken (E, Status, Message, Last);
   end Run_Test;

end Interpres.VM;
