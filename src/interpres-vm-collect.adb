with System; use System;

--  The garbage collector: marks what the script can still reach, frees the
--  rest, and packs the unit pool and the slot pool.
--
--  It runs only between two instructions, so nothing is half made. Its
--  roots are
--    - the stack up to Sp, the frames, the handlers, the jobs, the timers
--      and the other tables below, exactly;
--    - what the built-ins have in their own variables: any word of the
--      machine's stack that could be a number of something, or an address
--      in a table, is taken for one (Look_Through). One taken wrongly only
--      keeps something longer.
--  Numbers never change, so nothing that holds one is rewritten. A place in
--  one of the two packed pools does change: only the tables hold those, and
--  a built-in must not keep one (or a view of a string's units) over a call
--  that can run script.
--
--  A Mark_Array has 0 for a free number (or one given out since the last
--  collection) and 1 or 2, in turn, for what the last collection kept.
separate (Interpres.VM)
procedure Collect is
   Tag     : constant Unsigned_8 := 3 - GC_Tag;
   Top     : Natural := 0;            --  of H.Work
   Weak    : Object_Id := 0;          --  the weak collections found, linked by Length

   Obj_Live, Str_Live, Shape_Live : Natural := 0;
   Shapes_Died : Boolean := False;
   --  The highest number still in use: the next collection looks no further
   --  than that (and what is given out after it).
   Obj_Top, Str_Top, Shape_Top, Ctx_Top : Natural := 0;
   Began : constant Ada.Calendar.Time := Ada.Calendar.Clock;

   function Word_At is new Ada.Unchecked_Conversion (System.Address, Unsigned_64);

   --  A number in the heap or the VM's tables that is free: a root was
   --  missed (looked for with INTERPRES_GC=check).
   procedure Dangling (What : String; N : Natural) is
   begin
      if GC_Check then
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "collector: freed " & What
                               & Natural'Image (N) & " is in use");
         raise Program_Error;
      end if;
   end Dangling;

   ------------------------------------------------------------------------
   --  Marking
   ------------------------------------------------------------------------

   procedure Mark_String (S : Natural) with Inline;
   procedure Mark_String (S : Natural) is
   begin
      if S /= 0 and then H.Str_Marks (S) /= Tag then
         if In_Use (H.Str_Run, H.Str_Marks, S) then
            H.Str_Marks (S) := Tag;
         else
            Dangling ("string", S);
         end if;
      end if;
   end Mark_String;

   procedure Mark_Object (O : Natural) with Inline;
   procedure Mark_Object (O : Natural) is
   begin
      if O /= 0 and then H.Obj_Marks (O) /= Tag then
         if In_Use (H.Obj_Run, H.Obj_Marks, O) then
            H.Obj_Marks (O) := Tag;
            Top := Top + 1;
            H.Work (Top) := O;
         else
            Dangling ("object", O);
         end if;
      end if;
   end Mark_Object;

   procedure Mark_Context (C : Natural) with Inline;
   procedure Mark_Context (C : Natural) is
   begin
      if C /= 0 and then H.Ctx_Marks (C) /= Tag then
         if In_Use (H.Ctx_Run, H.Ctx_Marks, C) then
            H.Ctx_Marks (C) := Tag;
            Top := Top + 1;
            H.Work (Top) := Max_Objects + C;
         else
            Dangling ("context", C);
         end if;
      end if;
   end Mark_Context;

   --  A shape needs its parents (its Jump is one of them), its key and its
   --  prototype.
   procedure Mark_Shape (S0 : Natural) is
      S : Natural := S0;
   begin
      while S /= 0 and then H.Shape_Marks (S) /= Tag loop
         if not In_Use (H.Shape_Run, H.Shape_Marks, S) then
            Dangling ("shape", S);
            return;
         end if;
         H.Shape_Marks (S) := Tag;
         Mark_String (H.Shapes (S).Key);
         Mark_Object (H.Shapes (S).Proto);
         S := H.Shapes (S).Parent;
      end loop;
   end Mark_Shape;

   procedure Mark_Big (N : Natural) is
   begin
      if N in 1 .. Big_Count and then Big_At (N) /= null then
         Big_Marks (N) := Tag;
      end if;
   end Mark_Big;

   procedure Mark_Value (V : Value) with Inline;
   procedure Mark_Value (V : Value) is
   begin
      case V.Kind is
         when String_Value => Mark_String (Sid (V));
         when Object_Value => Mark_Object (Oid (V));
         when BigInt_Value => Mark_Big (Natural (V.P));
         when others => null;
      end case;
   end Mark_Value;

   procedure Mark_Slots (First : Slot_Index; Count : Natural) is
   begin
      for K in First .. First + Count - 1 loop
         Mark_Value (H.Slots (K));
      end loop;
   end Mark_Slots;

   procedure Mark_Coroutine (G : Natural) is
   begin
      if G = 0 or else Gen_Marks (G) then
         return;
      end if;
      Gen_Marks (G) := True;
      declare
         X : Gen_Rec renames Gens (G);
      begin
         if X.State = Gen_Done then
            return;
         end if;
         Mark_Context (X.Ctx);
         Mark_Object (X.Callee);
         Mark_Value (X.This);
         Mark_Object (X.Args);
         Mark_Value (X.New_Target);
         Mark_Object (X.Promise);
         Mark_Object (X.Obj);
         Mark_Slots (X.Saved, X.Len);
         for K in 1 .. X.NH loop
            Mark_Context (X.Hs (K).Ctx);
         end loop;
      end;
   end Mark_Coroutine;

   --  What the object O holds.
   procedure Look_In (O : Object_Id) is
      X : Object renames H.Objects (O);
   begin
      Mark_Object (X.Proto);
      Mark_Shape (X.Shape);
      Mark_Shape (X.Root);
      if X.Slots /= 0 then
         Mark_Slots (X.Slots, Natural'Min (X.Capacity, H.Shapes (X.Shape).Count));
      end if;
      if X.Elements /= 0 then
         Mark_Slots (X.Elements, Natural'Min (X.Length, X.Elem_Cap));
      end if;
      Mark_Context (X.Context);
      Mark_Value (X.This_Value);
      case X.Class is
         when Weak_Map_Object | Weak_Set_Object =>
            --  Its entries wait until the rest is marked (Look_In_Weak).
            X.Length := Weak;
            Weak := O;
            return;
         when Iterator_Object =>
            --  Home says how it goes, and is no object.
            if X.This_Value.Kind = Object_Value
              and then H.Objects (Oid (X.This_Value)).Class in Map_Object | Set_Object
            then
               H.Objects (Oid (X.This_Value)).Walked := True;
            end if;
            Mark_Object (X.Target);
            return;
         when Promise_Object =>
            Mark_Object (X.Target);       --  Home: it is handled
            return;
         when Native_Function =>
            Mark_String (X.Code);
            if X.Native in Native_Id'Pos (N_Async_Ful) | Native_Id'Pos (N_Async_Rej)
              and then X.This_Value.Kind = Number_Value
            then
               Mark_Coroutine (Natural (LF (X.This_Value)));
            end if;
         when Generator_Object =>
            if X.Native in 1 .. Gen_Count and then Gens (X.Native).Obj = O then
               Mark_Coroutine (X.Native);
            end if;
         when RegExp_Object =>
            if X.Code /= 0 then
               Regex_Marks (X.Code) := True;
            end if;
         when others =>
            null;
      end case;
      Mark_Object (X.Home);
      Mark_Object (X.Target);
   end Look_In;

   procedure Drain is
      N : Natural;
   begin
      while Top > 0 loop
         N := H.Work (Top);
         Top := Top - 1;
         if N <= Max_Objects then
            Look_In (N);
         else
            Mark_Context (H.Contexts (N - Max_Objects).Parent);
            Mark_Slots (H.Contexts (N - Max_Objects).Slots, H.Contexts (N - Max_Objects).Count);
         end if;
      end loop;
   end Drain;

   --  The array a weak collection keeps its keys or values in, without them.
   procedure Mark_Outside (A : Object_Id) is
   begin
      if A /= 0 and then H.Obj_Marks (A) /= Tag then
         H.Obj_Marks (A) := Tag;
         Mark_Object (H.Objects (A).Proto);
         Mark_Shape (H.Objects (A).Shape);
      end if;
   end Mark_Outside;

   function Is_Live (V : Value) return Boolean is
     (V.Kind /= Object_Value or else H.Obj_Marks (Oid (V)) = Tag);

   --  A weak collection's value is held by its key: again and again, until
   --  no key found has a value not yet marked. Then the entries whose key
   --  was not found go.
   procedure Look_In_Weak is
      M     : Object_Id;
      Again : Boolean := True;
   begin
      while Again loop
         Again := False;
         M := Weak;
         while M /= 0 loop
            declare
               Keys : constant Object_Id := H.Objects (M).Target;
               Vals : constant Object_Id := H.Objects (M).Home;
            begin
               Mark_Outside (Keys);
               Mark_Outside (Vals);
               if Vals /= 0 then
                  for K in 0 .. H.Objects (Keys).Length - 1 loop
                     declare
                        Key : constant Value := Element (H.all, Keys, K);
                     begin
                        if Key.Kind /= Empty and then Is_Live (Key) then
                           Mark_Value (Element (H.all, Vals, K));
                        end if;
                     end;
                  end loop;
               end if;
            end;
            M := H.Objects (M).Length;
         end loop;
         if Top > 0 then
            Again := True;
            Drain;         --  may find more weak collections, which go in front
         end if;
      end loop;
      M := Weak;
      while M /= 0 loop
         declare
            Keys : constant Object_Id := H.Objects (M).Target;
            Next : constant Object_Id := H.Objects (M).Length;
         begin
            for K in 0 .. H.Objects (Keys).Length - 1 loop
               if not Is_Live (Element (H.all, Keys, K)) then
                  H.Slots (H.Objects (Keys).Elements + K) := Empty_Value;
                  if H.Objects (M).Home /= 0 then
                     H.Slots (H.Objects (H.Objects (M).Home).Elements + K) := Undefined_Value;
                  end if;
                  H.Objects (M).Size := H.Objects (M).Size - 1;
               end if;
            end loop;
            H.Objects (M).Length := 0;
            M := Next;
         end;
      end loop;
   end Look_In_Weak;

   ------------------------------------------------------------------------
   --  Roots
   ------------------------------------------------------------------------

   --  A number from the machine's stack: whatever has it.
   procedure Maybe (N : Natural) is
   begin
      if N <= H.Obj_Count and then In_Use (H.Obj_Run, H.Obj_Marks, N) then
         Mark_Object (N);
      end if;
      if N <= H.Str_Count and then In_Use (H.Str_Run, H.Str_Marks, N) then
         Mark_String (N);
      end if;
      if N <= H.Ctx_Count and then In_Use (H.Ctx_Run, H.Ctx_Marks, N) then
         Mark_Context (N);
      end if;
      if N <= H.Shape_Count and then In_Use (H.Shape_Run, H.Shape_Marks, N) then
         Mark_Shape (N);
      end if;
      Mark_Big (N);
   end Maybe;

   --  The compiler may keep only an entry's address, or its number times a
   --  part of the entry's size.
   procedure Maybe_In (W : Unsigned_64; Table : System.Address; Size, Count : Natural) is
      From : constant Unsigned_64 := Word_At (Table);
      Full : constant Unsigned_64 := Unsigned_64 (Size) * Unsigned_64 (Count + 1);
      Part : Natural := Size;
   begin
      if W >= From and then W < From + Full then
         Maybe (Natural ((W - From) / Unsigned_64 (Size)) + 1);
      elsif W <= Full then
         for Halving in 1 .. 4 loop
            if Part > 1 and then W mod Unsigned_64 (Part) = 0 then
               Maybe (Natural (W / Unsigned_64 (Part)));
            end if;
            exit when Part mod 2 /= 0;
            Part := Part / 2;
         end loop;
      end if;
   end Maybe_In;

   procedure Look_Through (From, To : Unsigned_64) is
      type Half is array (1 .. 2) of Unsigned_32;
      function Halves is new Ada.Unchecked_Conversion (Unsigned_64, Half);
      function To_Address is new Ada.Unchecked_Conversion (Unsigned_64, System.Address);
      A : Unsigned_64 := From - From mod 8;
   begin
      while A < To loop
         declare
            W : Unsigned_64 with Import, Address => To_Address (A);
            P : constant Half := Halves (W);
         begin
            for N of P loop
               if N in 1 .. Unsigned_32 (Max_Strings) then
                  Maybe (Natural (N));
               end if;
            end loop;
            if W /= 0 then
               Maybe_In (W, H.Objects'Address, Object_Table'Component_Size / 8, H.Obj_Count);
               Maybe_In (W, H.Strings'Address, String_Table'Component_Size / 8, H.Str_Count);
               Maybe_In (W, H.Contexts'Address, Context_Table'Component_Size / 8, H.Ctx_Count);
            end if;
         end;
         A := A + 8;
      end loop;
   end Look_Through;

   procedure Mark_Roots is
   begin
      --  What the engine is made of.
      for O in 1 .. Base_Objects loop
         Mark_Object (O);
      end loop;
      for S in 1 .. Base_Strings loop
         Mark_String (S);
      end loop;
      for S of Unit_Strings loop
         Mark_String (S);
      end loop;
      for S of Small_Strings loop
         Mark_String (S);
      end loop;
      for N of Small_Bigs loop
         Mark_Big (N);
      end loop;
      for K in 1 .. Symbol_Count loop
         Mark_String (Symbols (K).Desc);
         Mark_String (Symbols (K).Key);
      end loop;
      for K in 1 .. Module_Count loop
         Mark_Object (Modules (K).NS);
         Mark_Object (Metas (K));
      end loop;
      for X of Regex_Cache loop
         if X.Index /= 0 then
            Mark_String (X.Src);
            Mark_String (X.Flags);
            Regex_Marks (X.Index) := True;
         end if;
      end loop;
      --  What an inline cache knows is kept, so that code stays quick when
      --  no object of a shape it makes is alive just now.
      for K in 1 .. Pg.Cache_Count loop
         Mark_Shape (Caches (K).Shape);
         Mark_Shape (Caches (K).Add_Shape);
         Mark_Shape (Caches (K).Next);
         Mark_Object (Caches (K).Holder);
      end loop;

      --  What is running.
      for K in 1 .. Sp loop
         Mark_Value (Stack (K));
      end loop;
      for K in 0 .. Fr loop
         Mark_Object (Frames (K).Callee);
         Mark_Value (Frames (K).This);
         Mark_Context (Frames (K).Caller_Ctx);
         Mark_Object (Frames (K).Args);
         Mark_Value (Frames (K).New_Target);
         Mark_Coroutine (Frames (K).Gen);
      end loop;
      for K in 1 .. Handler_Top loop
         Mark_Context (Handlers (K).Ctx);
      end loop;
      Mark_Context (Ctx);
      Mark_Value (Native_New_Target);
      Mark_Value (Exc);
      Mark_Value (Caught);

      --  What will run.
      for K in Job_Head .. Job_Tail loop
         Mark_Value (Jobs (K).A);
         Mark_Value (Jobs (K).B);
         Mark_Value (Jobs (K).C);
      end loop;
      for K in 1 .. Unhandled_Count loop
         Mark_Object (Unhandled (K));
      end loop;
      for K in 1 .. Timer_Count loop
         if Timers (K).Live then
            Mark_Value (Timers (K).Fn);
            Mark_Object (Timers (K).Args);
         end if;
      end loop;
      Look_Through (Word_At (Native_Top), Word_At (Native_Stack));
   end Mark_Roots;

   ------------------------------------------------------------------------
   --  Freeing
   ------------------------------------------------------------------------

   procedure Sweep_Shapes is
   begin
      for S in 1 .. H.Shape_Count loop
         if H.Shape_Marks (S) = Tag then
            Shape_Live := Shape_Live + 1;
            Shape_Top := S;
         elsif In_Use (H.Shape_Run, H.Shape_Marks, S) then
            Shapes_Died := True;
            Forget_Shape (H.all, S);
         end if;
      end loop;
      --  (The marks are set to 0 once the strings' lists are cleared.)
   end Sweep_Shapes;

   procedure Sweep_Strings is
   begin
      for S in 1 .. H.Str_Count loop
         declare
            X : String_Entry renames H.Strings (S);
         begin
            if H.Str_Marks (S) /= Tag and then In_Use (H.Str_Run, H.Str_Marks, S) then
               if X.Permanent then
                  H.Str_Marks (S) := Tag;
               elsif X.Interned then
                  Forget_Atom (H.all, S);
               end if;
            end if;
            if H.Str_Marks (S) = Tag then
               Str_Live := Str_Live + 1;
               Str_Top := S;
               X.Room := 0;
               if Shapes_Died and then X.Shapes /= 0 then
                  --  The shapes with this key, without the dead ones.
                  declare
                     P : Shape_Id := X.Shapes;
                     N : Shape_Id;
                  begin
                     while P /= 0 and then H.Shape_Marks (P) /= Tag loop
                        P := H.Shapes (P).Same_Key;
                     end loop;
                     X.Shapes := P;
                     while P /= 0 loop
                        N := H.Shapes (P).Same_Key;
                        while N /= 0 and then H.Shape_Marks (N) /= Tag loop
                           N := H.Shapes (N).Same_Key;
                        end loop;
                        H.Shapes (P).Same_Key := N;
                        P := N;
                     end loop;
                  end;
               end if;
            else
               H.Str_Marks (S) := 0;
               X.Interned := False;
               X.Length := 0;
               X.Room := 0;
            end if;
         end;
      end loop;
      for S in 1 .. H.Shape_Count loop
         if H.Shape_Marks (S) /= Tag then
            H.Shape_Marks (S) := 0;
         end if;
      end loop;
   end Sweep_Strings;

   procedure Sweep_Others is
      use type Interpres.Regex.Pattern_Access;
      procedure Free is new Ada.Unchecked_Deallocation (Interpres.Bignum.Big, Big_Access);
      procedure Free is new Ada.Unchecked_Deallocation (Interpres.Regex.Pattern, Interpres.Regex.Pattern_Access);
      Live : Natural := 0;
      Last : Natural := 0;
   begin
      Big_Bytes := 0;
      for N in 1 .. Big_Count loop
         declare
            B : Big_Access renames Bigs (N / Big_Chunk) (N mod Big_Chunk);
         begin
            if B /= null then
               if Big_Marks (N) = Tag then
                  Big_Bytes := Big_Bytes + Big_Size (B.all);
                  Live := Live + 1;
                  Last := N;
               else
                  Free (B);
               end if;
            end if;
         end;
      end loop;
      Big_Count := Last;
      Big_Next := 0;
      Big_Used := Live;
      Big_Limit := Live + Natural'Max (2**18, Natural'Min (Live, (Max_Bigs - Live) / 2));
      Big_Bytes_Limit := 2 * Big_Bytes + 2**26;

      Live := 0;
      for N in 1 .. Regex_Count loop
         if Regex_Marks (N) then
            Live := Live + 1;
            Regex_Marks (N) := False;
         elsif Regexes (N) /= null then
            Free (Regexes (N));
         end if;
      end loop;
      Regex_Next := 0;
      Regex_Used := Live;
      Regex_Limit := Live + Natural'Max (1000, Natural'Min (Live, (Max_Regexes - Live) / 2));

      Live := 0;
      for G in 1 .. Gen_Count loop
         if Gen_Marks (G) and then Gens (G).State /= Gen_Done then
            Live := Live + 1;
         else
            if Gens (G).State in Gen_Start | Gen_Suspended then
               Free_Coroutine (G);       --  nothing can go on with it
            end if;
            Gens (G).Saved := 0;
            Gens (G).Cap := 0;
         end if;
         Gen_Marks (G) := False;
      end loop;
      Gen_Limit := Live + Natural'Min (Natural'Max (1000, Live), (Max_Gens - Live) / 2);
   end Sweep_Others;

   --  A Map or Set most of whose entries are deleted, and that nothing is
   --  walking, without them.
   procedure Tighten (M : Object_Id) is
      Keys : constant Object_Id := H.Objects (M).Target;
      Vals : constant Object_Id := H.Objects (M).Home;
      N    : Natural := 0;
   begin
      for K in 0 .. H.Objects (Keys).Length - 1 loop
         if Element (H.all, Keys, K).Kind /= Empty then
            H.Slots (H.Objects (Keys).Elements + N) := H.Slots (H.Objects (Keys).Elements + K);
            if Vals /= 0 then
               H.Slots (H.Objects (Vals).Elements + N) := H.Slots (H.Objects (Vals).Elements + K);
            end if;
            N := N + 1;
         end if;
      end loop;
      H.Objects (Keys).Length := N;
      if Vals /= 0 then
         H.Objects (Vals).Length := N;
      end if;
      H.Objects (M).Table_Cap := Natural'Min (H.Objects (M).Table_Cap, 4 * N + 8);
      for K in 0 .. H.Objects (M).Table_Cap - 1 loop
         H.Slots (H.Objects (M).Table + K) := Empty_Value;
      end loop;
      for K in 1 .. N loop
         Table_Insert (M, K);
      end loop;
   end Tighten;

   ------------------------------------------------------------------------
   --  Packing
   ------------------------------------------------------------------------

   function Ones (W : Unsigned_64) return Integer
   with Import, Convention => Intrinsic, External_Name => "__builtin_popcountll";
   function Zeros_Below (W : Unsigned_64) return Integer
   with Import, Convention => Intrinsic, External_Name => "__builtin_ctzll";

   --  The places First .. First + N - 1 are in use (place P has bit P - 1).
   procedure Keep (Bits : in out Bit_Array; First, N : Natural) is
      A : constant Natural := Integer'Max (First, 1) - 1;
      Z : constant Natural := A + Integer'Max (N, 1) - 1;
      Left  : Unsigned_64;
      Right : Unsigned_64;
   begin
      if N = 0 then
         return;
      end if;
      Left := Shift_Left (Unsigned_64'Last, A mod 64);
      Right := Shift_Right (Unsigned_64'Last, 63 - Z mod 64);
      if A / 64 = Z / 64 then
         Bits (A / 64) := Bits (A / 64) or (Left and Right);
      else
         Bits (A / 64) := Bits (A / 64) or Left;
         for K in A / 64 + 1 .. Z / 64 - 1 loop
            Bits (K) := Unsigned_64'Last;
         end loop;
         Bits (Z / 64) := Bits (Z / 64) or Right;
      end if;
   end Keep;

   --  How many are in use before each word; Total is all of them.
   procedure Add_Up (Bits : Bit_Array; Base : in out Base_Array; Last : Natural; Total : out Natural) is
   begin
      Total := 0;
      for K in 0 .. Last loop
         Base (K) := Total;
         Total := Total + Ones (Bits (K));
      end loop;
   end Add_Up;

   function Moved (Bits : Bit_Array; Base : Base_Array; P : Natural) return Natural is
     (Base ((P - 1) / 64)
      + Ones (Bits ((P - 1) / 64) and (Shift_Left (Unsigned_64'(1), (P - 1) mod 64) - 1)) + 1) with Inline;

   --  Slide what is in use down, a stretch at a time, and clear the bits.
   procedure Slide (Bits : in out Bit_Array; Last : Natural; Table : System.Address; Size : Natural) is
      procedure C_Move (To, From : System.Address; N : Unsigned_64)
      with Import, Convention => C, External_Name => "memmove";
      function To_Address is new Ada.Unchecked_Conversion (Unsigned_64, System.Address);
      First : constant Unsigned_64 := Word_At (Table);
      Bytes : constant Unsigned_64 := Unsigned_64 (Size);
      To    : Natural := 0;       --  places filled
      From  : Natural := 0;       --  the stretch being put together
      Len   : Natural := 0;

      procedure Move_Stretch is
      begin
         if Len > 0 and then From /= To then
            C_Move (To_Address (First + Unsigned_64 (To) * Bytes), To_Address (First + Unsigned_64 (From) * Bytes),
                    Unsigned_64 (Len) * Bytes);
         end if;
         To := To + Len;
         Len := 0;
      end Move_Stretch;
   begin
      for K in 0 .. Last loop
         declare
            W  : Unsigned_64 := Bits (K);
            At_Bit, N : Natural;
         begin
            Bits (K) := 0;
            while W /= 0 loop
               At_Bit := Zeros_Below (W);
               N := (if Shift_Right (W, At_Bit) = Unsigned_64'Last then 64
                     else Zeros_Below (not Shift_Right (W, At_Bit)));
               if Len > 0 and then From + Len /= 64 * K + At_Bit then
                  Move_Stretch;
               end if;
               if Len = 0 then
                  From := 64 * K + At_Bit;
               end if;
               Len := Len + N;
               W := (if At_Bit + N >= 64 then 0 else W and Shift_Left (Unsigned_64'Last, At_Bit + N));
            end loop;
         end;
      end loop;
      Move_Stretch;
   end Slide;

   --  The pages past the next limit go back to the system.
   procedure Give_Back (Table : System.Address; Size, Limit, Was : Natural) is
      procedure Advise (A : Unsigned_64; N : Unsigned_64; What : Integer)
      with Import, Convention => C, External_Name => "madvise";
      Page : constant := 4096;
      From : constant Unsigned_64 := (Word_At (Table) + Unsigned_64 (Limit) * Unsigned_64 (Size) + Page) / Page * Page;
      To   : constant Unsigned_64 := (Word_At (Table) + Unsigned_64 (Was) * Unsigned_64 (Size)) / Page * Page;
   begin
      if To > From + 2**20 then
         Advise (From, To - From, 4);     --  MADV_DONTNEED
      end if;
   end Give_Back;

   --  Room for as much again as is in use, and at least Least; none at all
   --  is kept back once the table is nearly full.
   function Limit_For (Live, Least, Max : Natural) return Natural is
     (if Max - Live < Max / 64 then Max
      else Live + Natural'Min (Natural'Max (Live, Least), (Max - Live) / 2));

   procedure Pack_Units is
      Was  : constant Natural := H.Unit_Count;
      Last : constant Natural := Was / 64;
      Now  : Natural;
   begin
      for S in 1 .. H.Str_Count loop
         if H.Str_Marks (S) = Tag then
            Keep (H.Unit_Bits, H.Strings (S).First, H.Strings (S).Length);
         end if;
      end loop;
      Add_Up (H.Unit_Bits, H.Unit_Base, Last, Now);
      for S in 1 .. H.Str_Count loop
         if H.Str_Marks (S) = Tag then
            H.Strings (S).First := (if H.Strings (S).Length = 0 then 1
                                    else Moved (H.Unit_Bits, H.Unit_Base, H.Strings (S).First));
         end if;
      end loop;
      Slide (H.Unit_Bits, Last, H.Units'Address, 2);
      H.Unit_Count := Now;
      H.Unit_Limit := Limit_For (Now, 2**23, Max_Units);
      Give_Back (H.Units'Address, 2, H.Unit_Limit, Was);
   end Pack_Units;

   procedure Pack_Slots is
      Was  : constant Natural := H.Slot_Count;
      Last : constant Natural := Was / 64;
      Now  : Natural;

      procedure Move (P : in out Slot_Index) is
      begin
         if P /= 0 then
            P := Moved (H.Slot_Bits, H.Slot_Base, P);
         end if;
      end Move;
   begin
      for O in 1 .. H.Obj_Count loop
         if H.Obj_Marks (O) = Tag then
            declare
               X : Object renames H.Objects (O);
            begin
               if X.Elements /= 0 and then X.Elem_Cap > 4 * X.Length + 32 then
                  X.Elem_Cap := X.Length;
                  if X.Length = 0 then
                     X.Elements := 0;
                  end if;
               end if;
               if X.Slots /= 0 then
                  Keep (H.Slot_Bits, X.Slots, X.Capacity);
               end if;
               if X.Elements /= 0 then
                  Keep (H.Slot_Bits, X.Elements, X.Elem_Cap);
               end if;
               if X.Table /= 0 then
                  Keep (H.Slot_Bits, X.Table, X.Table_Cap);
               end if;
            end;
         end if;
      end loop;
      for C in 1 .. H.Ctx_Count loop
         if H.Ctx_Marks (C) = Tag and then H.Contexts (C).Slots /= 0 then
            Keep (H.Slot_Bits, H.Contexts (C).Slots, H.Contexts (C).Count);
         end if;
      end loop;
      for G in 1 .. Gen_Count loop
         if Gens (G).Saved /= 0 then
            Keep (H.Slot_Bits, Gens (G).Saved, Gens (G).Cap);
         end if;
      end loop;

      Add_Up (H.Slot_Bits, H.Slot_Base, Last, Now);

      --  A module binding's cache has the place of a context's slot.
      for K in 1 .. Pg.Cache_Count loop
         if Caches (K).Place = In_Binding and then Caches (K).Shape /= 0 then
            if Caches (K).Slot in 1 .. Was
              and then (Shift_Right (H.Slot_Bits ((Caches (K).Slot - 1) / 64), (Caches (K).Slot - 1) mod 64) and 1) = 1
            then
               Move (Caches (K).Slot);
            else
               Caches (K) := (others => <>);
            end if;
         end if;
      end loop;
      for O in 1 .. H.Obj_Count loop
         if H.Obj_Marks (O) = Tag then
            Move (H.Objects (O).Slots);
            Move (H.Objects (O).Elements);
            Move (H.Objects (O).Table);
         end if;
      end loop;
      for C in 1 .. H.Ctx_Count loop
         if H.Ctx_Marks (C) = Tag then
            Move (H.Contexts (C).Slots);
         end if;
      end loop;
      for G in 1 .. Gen_Count loop
         Move (Gens (G).Saved);
      end loop;
      Slide (H.Slot_Bits, Last, H.Slots'Address, Slot_Pool'Component_Size / 8);
      H.Slot_Count := Now;
      H.Slot_Limit := Natural'Min (Limit_For (Now, 2**21, Max_Slots), Max_Slots - Slot_Margin);
      Give_Back (H.Slots'Address, Slot_Pool'Component_Size / 8, H.Slot_Limit, Was);
   end Pack_Slots;

begin
   --  Compiled code gives contexts out without counting them.
   if H.Ctx_Run.Last > H.Ctx_Count then
      H.Ctx_Count := H.Ctx_Run.Last;
   end if;

   Mark_Roots;
   Drain;
   Look_In_Weak;

   Sweep_Shapes;
   Sweep_Strings;
   Sweep_Others;
   for O in 1 .. H.Obj_Count loop
      declare
         X : Object renames H.Objects (O);
      begin
         if H.Obj_Marks (O) = Tag then
            Obj_Live := Obj_Live + 1;
            Obj_Top := O;
            if X.Class in Map_Object | Set_Object | Weak_Map_Object | Weak_Set_Object and then X.Target /= 0 then
               if not X.Walked and then H.Objects (X.Target).Length > 2 * X.Size + 32 then
                  Tighten (O);
               end if;
               X.Walked := False;
            end if;
         else
            H.Obj_Marks (O) := 0;
            if GC_Check then
               X := (others => <>);
            end if;
         end if;
      end;
   end loop;
   for C in 1 .. H.Ctx_Count loop
      if H.Ctx_Marks (C) = Tag then
         Ctx_Top := C;
      else
         H.Ctx_Marks (C) := 0;
      end if;
   end loop;
   --  (Answers about freed shapes and keys.)
   H.Lookups := [others => <>];

   Pack_Units;
   Pack_Slots;

   Give_Back (H.Objects'Address, Object_Table'Component_Size / 8, Obj_Top + 2**18, H.Obj_Count);
   Give_Back (H.Strings'Address, String_Table'Component_Size / 8, Str_Top + 2**19, H.Str_Count);
   H.Obj_Count := Obj_Top;
   H.Str_Count := Str_Top;
   H.Shape_Count := Shape_Top;
   H.Ctx_Count := Ctx_Top;

   --  Every free number may be given out again.
   H.Obj_Run := (0, 0);
   H.Str_Run := (0, 0);
   H.Shape_Run := (0, 0);
   H.Ctx_Run := (0, 0);
   H.Obj_Used := Obj_Live;
   H.Str_Used := Str_Live;
   H.Shape_Used := Shape_Live;
   H.Obj_Limit := Limit_For (Obj_Live, 2**19, Max_Objects);
   H.Str_Limit := Limit_For (Str_Live, 2**20, Max_Strings);
   H.Shape_Limit := Limit_For (Shape_Live, 2**16, Max_Shapes);
   GC_Tag := Tag;
   GC_Count := GC_Count + 1;
   if GC_Log then
      declare
         use Ada.Calendar;
         Ms : constant Natural := Natural ((Clock - Began) * 1000.0);
      begin
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "collection" & GC_Count'Image & ":" & Ms'Image & " ms, left"
                               & Obj_Live'Image & " objects," & Str_Live'Image & " strings,"
                               & H.Slot_Count'Image & " slots," & H.Unit_Count'Image & " units,"
                               & Shape_Live'Image & " shapes");
      end;
   end if;
end Collect;
