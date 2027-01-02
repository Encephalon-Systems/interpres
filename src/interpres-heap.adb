with Interpres.UTF8;

package body Interpres.Heap with SPARK_Mode is

   procedure Reset (H : in out Store; Zeroed : Boolean := False) is
   begin
      H.Unit_Count := 0;
      H.Str_Count := 0;
      H.Shape_Count := 0;
      H.Proto_Epoch := 1;
      H.Obj_Count := 0;
      H.Slot_Count := 0;
      H.Ctx_Count := 0;
      H.Full := False;
      H.Obj_Run := (0, Max_Objects);
      H.Str_Run := (0, Max_Strings);
      H.Shape_Run := (0, Max_Shapes);
      H.Ctx_Run := (0, Max_Contexts);
      H.Obj_Used := 0;
      H.Str_Used := 0;
      H.Shape_Used := 0;
      H.Obj_Limit := Max_Objects;
      H.Str_Limit := Max_Strings;
      H.Shape_Limit := Max_Shapes;
      H.Unit_Limit := Max_Units;
      H.Slot_Limit := Max_Slots - Slot_Margin;
      H.Due := False;
      H.Permanent := False;
      if not Zeroed then
         H.Obj_Marks := [others => 0];
         H.Str_Marks := [others => 0];
         H.Shape_Marks := [others => 0];
         H.Ctx_Marks := [others => 0];
         H.Unit_Bits := [others => 0];
         H.Slot_Bits := [others => 0];
         H.Atoms := [others => 0];
         H.Links := [others => 0];
         H.Lookups := [others => <>];
      end if;
   end Reset;

   --  The next number of R, which the caller then counts. A run used up is
   --  followed by the next free numbers; N is 0 when there are none.
   procedure Next_Run (R : in out Run; Marks : Mark_Array; Count : Natural; N : out Natural) is
      First : Natural := R.Stop + 1;
      Last  : Natural;
   begin
      while First <= Count and then Marks (First) /= 0 loop
         First := First + 1;
      end loop;
      if First > Marks'Last then
         N := 0;
         return;
      end if;
      Last := First;
      while Last < Count and then Marks (Last + 1) = 0 loop
         Last := Last + 1;
      end loop;
      R := (Last => First, Stop => (if Last >= Count then Marks'Last else Last));
      N := First;
   end Next_Run;

   procedure Take (R : in out Run; Marks : Mark_Array; Count : Natural; N : out Natural) with Inline;
   procedure Take (R : in out Run; Marks : Mark_Array; Count : Natural; N : out Natural) is
   begin
      if R.Last < R.Stop then
         R.Last := R.Last + 1;
         N := R.Last;
      else
         Next_Run (R, Marks, Count, N);
      end if;
   end Take;

   ------------------------------------------------------------------------
   --  Strings
   ------------------------------------------------------------------------

   procedure New_Entry (H : in out Store; First : Positive; Len : Natural; S : out String_Id) is
   begin
      Take (H.Str_Run, H.Str_Marks, H.Str_Count, S);
      if S = 0 then
         H.Full := True;
         return;
      end if;
      if S > H.Str_Count then
         H.Str_Count := S;
      end if;
      H.Str_Used := H.Str_Used + 1;
      if H.Str_Used > H.Str_Limit or else H.Unit_Count > H.Unit_Limit then
         H.Due := True;
      end if;
      H.Strings (S) := (First => First, Length => Len, Permanent => H.Permanent, others => <>);
   end New_Entry;

   procedure Make_String (H : in out Store; U : Unit_Array; S : out String_Id) is
   begin
      S := 0;
      if U'Length > Max_Units - H.Unit_Count then
         H.Full := True;
         return;
      end if;
      H.Units (H.Unit_Count + 1 .. H.Unit_Count + U'Length) := U;
      New_Entry (H, H.Unit_Count + 1, U'Length, S);
      H.Unit_Count := H.Unit_Count + U'Length;
   end Make_String;

   procedure Make_From_UTF8 (H : in out Store; T : String; S : out String_Id);

   function Is_ASCII (T : String) return Boolean is (for all C of T => Character'Pos (C) < 16#80#);

   procedure Make_String (H : in out Store; T : String; S : out String_Id) is
   begin
      if not Is_ASCII (T) then
         Make_From_UTF8 (H, T, S);
         return;
      end if;
      S := 0;
      if T'Length > Max_Units - H.Unit_Count then
         H.Full := True;
         return;
      end if;
      for K in 1 .. T'Length loop
         H.Units (H.Unit_Count + K) := Character'Pos (T (T'First + K - 1));
      end loop;
      New_Entry (H, H.Unit_Count + 1, T'Length, S);
      H.Unit_Count := H.Unit_Count + T'Length;
   end Make_String;

   procedure Make_From_UTF8 (H : in out Store; T : String; S : out String_Id) is
      B : Byte_Array (1 .. T'Length);
      U : Unit_Array (1 .. T'Length * 2 + 1);
      N : Natural := 0;
      I : Positive := 1;
   begin
      for K in T'Range loop
         B (K - T'First + 1) := Byte (Character'Pos (T (K)));
      end loop;
      while I <= B'Last loop
         declare
            C : Interpres.UTF8.Scalar;
            L : Natural;
         begin
            Interpres.UTF8.Decode (B, I, C, L);
            if L = 0 then
               C := 16#FFFD#;
               L := 1;
            end if;
            Append (U, N, C);
            I := I + L;
         end;
      end loop;
      Make_String (H, U (1 .. N), S);
   end Make_From_UTF8;

   --  N units of the pool from From, copied to To (apart from them).
   procedure Copy_Units (H : in out Store; From, To : Positive; N : Natural) is
   begin
      if N <= 8 then
         for K in 0 .. N - 1 loop
            H.Units (To + K) := H.Units (From + K);
         end loop;
      else
         H.Units (To .. To + N - 1) := H.Units (From .. From + N - 1);
      end if;
   end Copy_Units;

   procedure Concat (H : in out Store; A, B : String_Id; S : out String_Id) is
      LA : constant Natural := Length (H, A);
      LB : constant Natural := Length (H, B);
   begin
      S := 0;
      if LB = 0 then
         S := A;
         return;
      elsif LA = 0 then
         S := B;
         return;
      elsif H.Strings (A).Room >= LB then
         --  A was left room: B's units go there. Only the newest string on
         --  these units may use it, so A gives its room up.
         declare
            First : constant Positive := H.Strings (A).First;
            Room  : constant Natural := H.Strings (A).Room - LB;
         begin
            Copy_Units (H, H.Strings (B).First, First + LA, LB);
            New_Entry (H, First, LA + LB, S);
            if S /= 0 then
               H.Strings (A).Room := 0;
               H.Strings (S).Room := Room;
               H.Strings (S).Built := True;
            end if;
         end;
         return;
      elsif H.Strings (A).First + LA = H.Strings (B).First then
         --  B's units already follow A's: one window over both.
         New_Entry (H, H.Strings (A).First, LA + LB, S);
         if S /= 0 then
            H.Strings (S).Built := True;
         end if;
         return;
      elsif LB > Max_Units - H.Unit_Count then
         H.Full := True;
         return;
      end if;
      if H.Strings (A).First + LA - 1 = H.Unit_Count then
         --  A ends the pool: B's units go after it, and the new string is
         --  a longer window on the same units (A itself is unchanged).
         Copy_Units (H, H.Strings (B).First, H.Unit_Count + 1, LB);
         H.Unit_Count := H.Unit_Count + LB;
         New_Entry (H, H.Strings (A).First, LA + LB, S);
      elsif LA > Max_Units - H.Unit_Count - LB then
         H.Full := True;
         return;
      else
         declare
            Start : constant Positive := H.Unit_Count + 1;
            Left  : constant Natural := Max_Units - H.Unit_Count - LA - LB;
            --  A string being built up gets room to double.
            Room  : constant Natural := (if H.Strings (A).Built and then LA >= 32 then LA + LB else 0);
         begin
            Copy_Units (H, H.Strings (A).First, Start, LA);
            Copy_Units (H, H.Strings (B).First, Start + LA, LB);
            H.Unit_Count := H.Unit_Count + LA + LB;
            New_Entry (H, Start, LA + LB, S);
            if S /= 0 and then Room <= Left then
               H.Strings (S).Room := Room;
               H.Unit_Count := H.Unit_Count + Room;
            end if;
         end;
      end if;
      if S /= 0 then
         H.Strings (S).Built := True;
      end if;
   end Concat;

   procedure Substring (H : in out Store; A : String_Id; From, To : Natural; S : out String_Id) is
      L : constant Natural := Length (H, A);
   begin
      if From >= 1 and then To <= L and then From <= To then
         New_Entry (H, H.Strings (A).First + From - 1, To - From + 1, S);
      else
         New_Entry (H, 1, 0, S);
      end if;
   end Substring;

   function Same_String (H : Store; A, B : String_Id) return Boolean is
   begin
      if A = B then
         return True;
      elsif Length (H, A) /= Length (H, B) then
         return False;
      elsif A not in 1 .. H.Str_Count or else B not in 1 .. H.Str_Count then
         return True;   --  both empty
      elsif H.Strings (A).Interned and then H.Strings (B).Interned
      then
         return False;   --  two atoms: two texts
      end if;
      declare
         L  : constant Natural := Length (H, A);
         FA : constant Positive := H.Strings (A).First;
         FB : constant Positive := H.Strings (B).First;
      begin
         return L = 0 or else H.Units (FA .. FA + L - 1) = H.Units (FB .. FB + L - 1);
      end;
   end Same_String;

   function Equals_Text (H : Store; A : String_Id; T : String) return Boolean is
   begin
      if Length (H, A) /= T'Length then
         return False;
      end if;
      for K in 1 .. T'Length loop
         if Unit (H, A, K) /= Code_Unit (Character'Pos (T (T'First + K - 1))) then
            return False;
         end if;
      end loop;
      return True;
   end Equals_Text;

   function Less_String (H : Store; A, B : String_Id) return Boolean is
      LA : constant Natural := Length (H, A);
      LB : constant Natural := Length (H, B);
   begin
      for K in 1 .. Natural'Min (LA, LB) loop
         if Unit (H, A, K) /= Unit (H, B, K) then
            return Unit (H, A, K) < Unit (H, B, K);
         end if;
      end loop;
      return LA < LB;
   end Less_String;

   function To_UTF8 (H : Store; S : String_Id) return String is
      L      : constant Natural := Length (H, S);
      Result : String (1 .. 3 * L + 1) := [others => ' '];
      Last   : Natural := 0;
      K      : Positive := 1;

      procedure Put (C : Natural) is
         procedure Byte_Out (B : Natural) is
         begin
            Last := Last + 1;
            Result (Last) := Character'Val (B);
         end Byte_Out;
      begin
         if C < 16#80# then
            Byte_Out (C);
         elsif C < 16#800# then
            Byte_Out (16#C0# + C / 64);
            Byte_Out (16#80# + C mod 64);
         elsif C < 16#10000# then
            Byte_Out (16#E0# + C / 4096);
            Byte_Out (16#80# + (C / 64) mod 64);
            Byte_Out (16#80# + C mod 64);
         else
            Byte_Out (16#F0# + C / 262144);
            Byte_Out (16#80# + (C / 4096) mod 64);
            Byte_Out (16#80# + (C / 64) mod 64);
            Byte_Out (16#80# + C mod 64);
         end if;
      end Put;
   begin
      while K <= L loop
         declare
            U : constant Code_Unit := Unit (H, S, K);
         begin
            if Is_Lead (U) and then K < L and then Is_Trail (Unit (H, S, K + 1)) then
               Put (Natural (Pair_Value (U, Unit (H, S, K + 1))));
               K := K + 2;
            elsif Is_Lead (U) or else Is_Trail (U) then
               Put (16#FFFD#);
               K := K + 1;
            else
               Put (Natural (U));
               K := K + 1;
            end if;
         end;
      end loop;
      return Result (1 .. Last);
   end To_UTF8;

   ------------------------------------------------------------------------
   --  Atoms
   ------------------------------------------------------------------------

   --  FNV-1a over the code units.
   function Hash_Of (H : Store; S : String_Id) return Unsigned_32 is
      V : Unsigned_32 := 2_166_136_261;
   begin
      for K in 1 .. Length (H, S) loop
         V := (V xor Unsigned_32 (Unit (H, S, K))) * 16_777_619;
      end loop;
      return V;
   end Hash_Of;

   procedure Hash_String (H : in out Store; S : String_Id; V : out Unsigned_32) is
   begin
      if S not in 1 .. H.Str_Count then
         V := Hash_Of (H, S);
         return;
      end if;
      if not H.Strings (S).Hashed then
         H.Strings (S).Hash := Hash_Of (H, S);
         H.Strings (S).Hashed := True;
      end if;
      V := H.Strings (S).Hash;
   end Hash_String;

   procedure Intern (H : in out Store; S : String_Id; A : out Atom) is
      V : Unsigned_32;
      B : Natural;
   begin
      A := 0;
      if S not in 1 .. H.Str_Count then
         return;
      elsif H.Strings (S).Interned then
         A := S;
         if H.Permanent then
            H.Strings (A).Permanent := True;
         end if;
         return;
      end if;
      Hash_String (H, S, V);
      B := Natural (V mod Atom_Buckets);
      for Probe in 1 .. Atom_Buckets loop
         declare
            Here : constant String_Id := H.Atoms (B);
         begin
            if Here = 0 then
               H.Atoms (B) := S;
               H.Strings (S).Interned := True;
               A := S;
               return;
            elsif H.Strings (Here).Hash = V and then Same_String (H, Here, S) then
               A := Here;
               if H.Permanent then
                  H.Strings (A).Permanent := True;
               end if;
               return;
            end if;
         end;
         B := (B + 1) mod Atom_Buckets;
      end loop;
      H.Full := True;
   end Intern;

   procedure Intern (H : in out Store; T : String; A : out Atom) is
      S : String_Id;
   begin
      if Is_ASCII (T) then
         declare
            V : Unsigned_32 := 2_166_136_261;     --  as Hash_Of
            B : Natural;
         begin
            for C of T loop
               V := (V xor Unsigned_32'(Character'Pos (C))) * 16_777_619;
            end loop;
            B := Natural (V mod Atom_Buckets);
            for Probe in 1 .. Atom_Buckets loop
               exit when H.Atoms (B) = 0;
               if H.Strings (H.Atoms (B)).Hash = V and then Equals_Text (H, H.Atoms (B), T) then
                  A := H.Atoms (B);
                  if H.Permanent then
                     H.Strings (A).Permanent := True;
                  end if;
                  return;
               end if;
               B := (B + 1) mod Atom_Buckets;
            end loop;
         end;
      end if;
      Make_String (H, T, S);
      Intern (H, S, A);
   end Intern;

   --  In an open table, the entry at Hole is gone and Home is where the one
   --  at Here would best be: it can move to Hole unless Home comes after Hole.
   function May_Fill (Hole, Here, Home : Natural) return Boolean is
     (if Hole <= Here then Home <= Hole or else Home > Here else Home <= Hole and then Home > Here);

   procedure Forget_Atom (H : in out Store; A : Atom) is
      Hole : Natural := Natural (H.Strings (A).Hash mod Atom_Buckets);
      Here : Natural;
   begin
      while H.Atoms (Hole) /= A loop
         if H.Atoms (Hole) = 0 then
            return;
         end if;
         Hole := (Hole + 1) mod Atom_Buckets;
      end loop;
      Here := Hole;
      loop
         Here := (Here + 1) mod Atom_Buckets;
         exit when H.Atoms (Here) = 0;
         if May_Fill (Hole, Here, Natural (H.Strings (H.Atoms (Here)).Hash mod Atom_Buckets)) then
            H.Atoms (Hole) := H.Atoms (Here);
            Hole := Here;
         end if;
      end loop;
      H.Atoms (Hole) := 0;
   end Forget_Atom;

   ------------------------------------------------------------------------
   --  Shapes
   ------------------------------------------------------------------------

   function Link_Hash (Base : Shape_Id; Key : Atom; Flags : Natural) return Natural is
     (Natural ((Unsigned_64 (Base) * 2_654_435_761 + Unsigned_64 (Key) * 40_503 + Unsigned_64 (Flags))
               mod Shape_Links));

   --  Where S's search starts in Links.
   function Link_Home (H : Store; S : Shape_Id) return Natural is
     (if H.Shapes (S).Key = 0 then Link_Hash (0, 0, 16 + H.Shapes (S).Proto)
      else Link_Hash (H.Shapes (S).Parent, H.Shapes (S).Key,
                      Boolean'Pos (H.Shapes (S).Enumerable) + 2 * Boolean'Pos (H.Shapes (S).Writable)
                      + 4 * Boolean'Pos (H.Shapes (S).Configurable) + 8 * Boolean'Pos (H.Shapes (S).Accessor)));

   procedure Forget_Shape (H : in out Store; S : Shape_Id) is
      Hole : Natural := Link_Home (H, S);
      Here : Natural;
   begin
      while H.Links (Hole) /= S loop
         if H.Links (Hole) = 0 then
            return;
         end if;
         Hole := (Hole + 1) mod Shape_Links;
      end loop;
      Here := Hole;
      loop
         Here := (Here + 1) mod Shape_Links;
         exit when H.Links (Here) = 0;
         if May_Fill (Hole, Here, Link_Home (H, H.Links (Here))) then
            H.Links (Hole) := H.Links (Here);
            Hole := Here;
         end if;
      end loop;
      H.Links (Hole) := 0;
   end Forget_Shape;

   procedure New_Shape (H : in out Store; S : out Shape_Id) is
   begin
      Take (H.Shape_Run, H.Shape_Marks, H.Shape_Count, S);
      if S = 0 then
         H.Full := True;
         return;
      end if;
      if S > H.Shape_Count then
         H.Shape_Count := S;
      end if;
      H.Shape_Used := H.Shape_Used + 1;
      if H.Shape_Used > H.Shape_Limit then
         H.Due := True;
      end if;
   end New_Shape;

   procedure Root (H : in out Store; Proto : Object_Id; S : out Shape_Id) is
      B : Natural;
   begin
      S := 0;
      if Proto in 1 .. H.Obj_Count and then H.Objects (Proto).Root /= 0 then
         S := H.Objects (Proto).Root;
         return;
      end if;
      B := Link_Hash (0, 0, 16 + Proto);
      for Probe in 1 .. Shape_Links loop
         declare
            Here : constant Shape_Id := H.Links (B);
         begin
            if Here = 0 then
               New_Shape (H, S);
               if S = 0 then
                  return;
               end if;
               H.Shapes (S) := (Parent => 0, Proto => Proto, Key => 0, Slot => 0, Count => 0, others => <>);
               H.Links (B) := S;
               if Proto in 1 .. H.Obj_Count then
                  H.Objects (Proto).Root := S;
               end if;
               return;
            elsif H.Shapes (Here).Parent = 0 and then H.Shapes (Here).Key = 0
              and then H.Shapes (Here).Proto = Proto
            then
               S := Here;
               return;
            end if;
         end;
         B := (B + 1) mod Shape_Links;
      end loop;
      H.Full := True;
   end Root;

   --  Jump pointers (Myers' skew-binary scheme): a shape with Count
   --  properties points at its parent or well past it, so that the
   --  ancestor with any given Count is at most about 2 log2 steps away.
   function Jump_Of (H : Store; Base : Shape_Id) return Shape_Id is
   begin
      if Base = 0 then
         return 0;
      end if;
      declare
         J : constant Shape_Id := H.Shapes (Base).Jump;
      begin
         if J /= 0 and then H.Shapes (J).Jump /= 0
           and then H.Shapes (Base).Count - H.Shapes (J).Count
                    = H.Shapes (J).Count - H.Shapes (H.Shapes (J).Jump).Count
         then
            return H.Shapes (J).Jump;
         else
            return Base;
         end if;
      end;
   end Jump_Of;

   --  The shape in Base's chain that has Count properties (Count <= Base's).
   function Ancestor (H : Store; Base : Shape_Id; Count : Natural) return Shape_Id is
      S : Shape_Id := Base;
   begin
      while S /= 0 and then H.Shapes (S).Count > Count loop
         if H.Shapes (S).Jump /= 0 and then H.Shapes (H.Shapes (S).Jump).Count >= Count then
            S := H.Shapes (S).Jump;
         else
            S := H.Shapes (S).Parent;
         end if;
      end loop;
      return S;
   end Ancestor;

   procedure Add_Key (H : in out Store; Base : Shape_Id; Key : Atom;
                      Enumerable, Writable, Configurable, Accessor : Boolean; S : out Shape_Id) is
      Flags : constant Natural := Boolean'Pos (Enumerable) + 2 * Boolean'Pos (Writable)
                                  + 4 * Boolean'Pos (Configurable) + 8 * Boolean'Pos (Accessor);
      B     : Natural := Link_Hash (Base, Key, Flags);
   begin
      S := 0;
      for Probe in 1 .. Shape_Links loop
         declare
            Here : constant Shape_Id := H.Links (B);
         begin
            if Here = 0 then
               New_Shape (H, S);
               if S = 0 then
                  return;
               end if;
               H.Shapes (S) :=
                 (Parent => Base, Proto => (if Base = 0 then 0 else H.Shapes (Base).Proto), Key => Key,
                  Slot => (if Base = 0 then 0 else H.Shapes (Base).Count),
                  Count => (if Base = 0 then 1 else H.Shapes (Base).Count + 1),
                  Enumerable => Enumerable, Writable => Writable, Configurable => Configurable,
                  Accessor => Accessor, Jump => Jump_Of (H, Base), Same_Key => H.Strings (Key).Shapes);
               H.Strings (Key).Shapes := S;
               H.Links (B) := S;
               return;
            elsif H.Shapes (Here).Parent = Base and then H.Shapes (Here).Key = Key
              and then H.Shapes (Here).Enumerable = Enumerable and then H.Shapes (Here).Writable = Writable
              and then H.Shapes (Here).Configurable = Configurable and then H.Shapes (Here).Accessor = Accessor
            then
               S := Here;
               return;
            end if;
         end;
         B := (B + 1) mod Shape_Links;
      end loop;
      H.Full := True;
   end Add_Key;

   procedure Find_Key (H : in out Store; Base : Shape_Id; Key : Atom; Found : out Shape_Id) is
      Few : constant := 8;   --  chains this short are walked, and this many shapes of one key tried
      B   : constant Unsigned_32 :=
        (Unsigned_32 (Base) * 2_654_435_761 xor Unsigned_32 (Key) * 40_503) mod Lookup_Size;
      S   : Shape_Id := Base;
   begin
      Found := 0;
      if Base = 0 or else Key = 0 or else H.Shapes (Base).Key = 0 then
         return;
      elsif H.Lookups (B).Base = Base and then H.Lookups (B).Key = Key then
         Found := H.Lookups (B).Found;
         return;
      end if;
      if H.Shapes (Base).Count > Few then
         --  The other way round: of the shapes that add Key, the one in
         --  Base's chain, when they are few.
         S := H.Strings (Key).Shapes;
         for Tries in 1 .. Few loop
            exit when S = 0;
            if H.Shapes (S).Count <= H.Shapes (Base).Count
              and then Ancestor (H, Base, H.Shapes (S).Count) = S
            then
               exit;
            end if;
            S := H.Shapes (S).Same_Key;
         end loop;
         if S = 0 or else (H.Shapes (S).Count <= H.Shapes (Base).Count
                           and then Ancestor (H, Base, H.Shapes (S).Count) = S)
         then
            Found := S;
            H.Lookups (B) := (Base => Base, Key => Key, Found => Found);
            return;
         end if;
         S := Base;
      end if;
      while S /= 0 and then H.Shapes (S).Key /= 0 loop
         if H.Shapes (S).Key = Key then
            Found := S;
            exit;
         end if;
         S := H.Shapes (S).Parent;
      end loop;
      H.Lookups (B) := (Base => Base, Key => Key, Found => Found);
   end Find_Key;

   ------------------------------------------------------------------------
   --  Objects
   ------------------------------------------------------------------------

   procedure New_Object (H : in out Store; Class : Object_Class; Proto : Object_Id; O : out Object_Id) is
   begin
      Take (H.Obj_Run, H.Obj_Marks, H.Obj_Count, O);
      if O = 0 then
         H.Full := True;
         return;
      end if;
      if O > H.Obj_Count then
         H.Obj_Count := O;
      end if;
      H.Obj_Used := H.Obj_Used + 1;
      if H.Obj_Used > H.Obj_Limit then
         H.Due := True;
      end if;
      H.Objects (O) := (Class => Class, Proto => Proto, others => <>);
      declare
         R : Shape_Id;
      begin
         Root (H, Proto, R);
         H.Objects (O).Shape := R;
      end;
   end New_Object;

   --  O's shape is about to change: what was found along a chain through it
   --  may no longer hold.
   procedure Touch (H : in out Store; O : Object_Id) is
   begin
      if H.Objects (O).Root /= 0 then
         H.Proto_Epoch := H.Proto_Epoch + 1;
      end if;
   end Touch;

   --  O's shape again from its root for Proto, with Key's attributes
   --  changed when Key is not 0 (the slots keep their places).
   procedure Rebuild (H : in out Store; O : Object_Id; Proto : Object_Id; Key : Atom;
                      Enumerable, Writable, Configurable, Accessor : Boolean) is
      N     : Natural := 0;
      S     : Shape_Id := H.Objects (O).Shape;
      New_S : Shape_Id;
   begin
      while S /= 0 and then H.Shapes (S).Key /= 0 loop
         N := N + 1;
         S := H.Shapes (S).Parent;
      end loop;
      declare
         Keys : array (1 .. N) of Shape_Id;
      begin
         S := H.Objects (O).Shape;
         for K in 1 .. N loop
            Keys (K) := S;
            S := H.Shapes (S).Parent;
         end loop;
         Root (H, Proto, New_S);
         for K in reverse 1 .. N loop
            declare
               E : constant Shape := H.Shapes (Keys (K));
            begin
               if Key /= 0 and then E.Key = Key then
                  Add_Key (H, New_S, E.Key, Enumerable, Writable, Configurable, Accessor, New_S);
               else
                  Add_Key (H, New_S, E.Key, E.Enumerable, E.Writable, E.Configurable, E.Accessor, New_S);
               end if;
               exit when New_S = 0;
            end;
         end loop;
      end;
      if New_S /= 0 then
         Touch (H, O);
         H.Objects (O).Proto := Proto;
         H.Objects (O).Shape := New_S;
      end if;
   end Rebuild;

   procedure Sort_Keys (H : in out Store; O : Object_Id) is
      N     : Natural := 0;
      S     : Shape_Id;
      New_S : Shape_Id;

      function Less (A, B : Atom) return Boolean is
         LA : constant Natural := Length (H, A);
         LB : constant Natural := Length (H, B);
      begin
         for K in 1 .. Natural'Min (LA, LB) loop
            if Unit (H, A, K) /= Unit (H, B, K) then
               return Unit (H, A, K) < Unit (H, B, K);
            end if;
         end loop;
         return LA < LB;
      end Less;
   begin
      if O not in 1 .. H.Obj_Count then
         return;
      end if;
      S := H.Objects (O).Shape;
      while S /= 0 and then H.Shapes (S).Key /= 0 loop
         N := N + 1;
         S := H.Shapes (S).Parent;
      end loop;
      declare
         Keys : array (1 .. N) of Shape_Id;
         Vals : array (1 .. N) of Value;
         Base : constant Slot_Index := H.Objects (O).Slots;
      begin
         S := H.Objects (O).Shape;
         for K in reverse 1 .. N loop
            Keys (K) := S;
            S := H.Shapes (S).Parent;
         end loop;
         --  Insertion sort: a namespace has few names.
         for K in 2 .. N loop
            declare
               X : constant Shape_Id := Keys (K);
               J : Natural := K - 1;
            begin
               while J >= 1 and then Less (H.Shapes (X).Key, H.Shapes (Keys (J)).Key) loop
                  Keys (J + 1) := Keys (J);
                  J := J - 1;
               end loop;
               Keys (J + 1) := X;
            end;
         end loop;
         for K in 1 .. N loop
            Vals (K) := H.Slots (Base + Slot_Index (H.Shapes (Keys (K)).Slot));
         end loop;
         Root (H, H.Objects (O).Proto, New_S);
         for K in 1 .. N loop
            declare
               E : constant Shape := H.Shapes (Keys (K));
            begin
               Add_Key (H, New_S, E.Key, E.Enumerable, E.Writable, E.Configurable, E.Accessor, New_S);
               exit when New_S = 0;
            end;
         end loop;
         if New_S /= 0 then
            Touch (H, O);
            H.Objects (O).Shape := New_S;
            S := New_S;
            for K in reverse 1 .. N loop
               H.Slots (Base + Slot_Index (H.Shapes (S).Slot)) := Vals (K);
               S := H.Shapes (S).Parent;
            end loop;
         end if;
      end;
   end Sort_Keys;

   procedure Lock (H : in out Store; O : Object_Id; Freeze : Boolean) is
      N     : Natural := 0;
      S     : Shape_Id;
      New_S : Shape_Id;
   begin
      if O not in 1 .. H.Obj_Count then
         return;
      end if;
      S := H.Objects (O).Shape;
      while S /= 0 and then H.Shapes (S).Key /= 0 loop
         N := N + 1;
         S := H.Shapes (S).Parent;
      end loop;
      declare
         Keys : array (1 .. N) of Shape_Id;
      begin
         S := H.Objects (O).Shape;
         for K in 1 .. N loop
            Keys (K) := S;
            S := H.Shapes (S).Parent;
         end loop;
         Root (H, H.Objects (O).Proto, New_S);
         for K in reverse 1 .. N loop
            declare
               E : constant Shape := H.Shapes (Keys (K));
            begin
               Add_Key (H, New_S, E.Key, E.Enumerable, E.Writable and then (E.Accessor or else not Freeze),
                        False, E.Accessor, New_S);
               exit when New_S = 0;
            end;
         end loop;
      end;
      if New_S /= 0 then
         Touch (H, O);
         H.Objects (O).Shape := New_S;
      end if;
   end Lock;

   procedure Set_Proto (H : in out Store; O : Object_Id; Proto : Object_Id) is
   begin
      if O not in 1 .. H.Obj_Count then
         return;
      end if;
      Rebuild (H, O, Proto, 0, False, False, False, False);
   end Set_Proto;

   procedure Set_Attributes (H : in out Store; O : Object_Id; Key : Atom;
                             Enumerable, Writable, Configurable, Accessor : Boolean) is
   begin
      if O not in 1 .. H.Obj_Count then
         return;
      end if;
      Rebuild (H, O, H.Objects (O).Proto, Key, Enumerable, Writable, Configurable, Accessor);
   end Set_Attributes;

   procedure Find_Own (H : in out Store; O : Object_Id; Key : Atom; Slot : out Slot_Index;
                       Entry_Shape : out Shape_Id) is
   begin
      Slot := 0;
      Entry_Shape := 0;
      if O in 1 .. H.Obj_Count then
         Find_Key (H, H.Objects (O).Shape, Key, Entry_Shape);
         if Entry_Shape /= 0 then
            Slot := H.Objects (O).Slots + H.Shapes (Entry_Shape).Slot;
            if H.Slots (Slot).Kind = Empty then   --  deleted
               Slot := 0;
               Entry_Shape := 0;
            end if;
         end if;
      end if;
   end Find_Own;

   --  Room in the slot pool for N values, at First.
   procedure Reserve (H : in out Store; N : Natural; First : out Slot_Index; Fill : Value := Empty_Value) is
   begin
      if N > Max_Slots - H.Slot_Count then
         H.Full := True;
         First := 0;
         return;
      end if;
      First := H.Slot_Count + 1;
      for K in First .. H.Slot_Count + N loop
         H.Slots (K) := Fill;
      end loop;
      H.Slot_Count := H.Slot_Count + N;
      if H.Slot_Count > H.Slot_Limit then
         H.Due := True;
      end if;
   end Reserve;

   procedure Delete_Own (H : in out Store; O : Object_Id; Key : Atom) is
      Slot : Slot_Index;
      E    : Shape_Id;
   begin
      Find_Own (H, O, Key, Slot, E);
      if Slot = 0 then
         return;
      end if;
      Touch (H, O);
      H.Slots (Slot) := Empty_Value;
      --  The last properties leave the shape; one in the middle stays in it
      --  with an Empty slot (other slots keep their places).
      E := H.Objects (O).Shape;
      while H.Shapes (E).Key /= 0 and then H.Slots (H.Objects (O).Slots + H.Shapes (E).Slot).Kind = Empty loop
         E := H.Shapes (E).Parent;
      end loop;
      H.Objects (O).Shape := E;
   end Delete_Own;

   --  O's shape and slots without its deleted properties.
   procedure Compact (H : in out Store; O : Object_Id) is
      N     : constant Natural := H.Shapes (H.Objects (O).Shape).Count;
      First : constant Slot_Index := H.Objects (O).Slots;
      Keys  : array (1 .. N) of Shape_Id;
      S     : Shape_Id := H.Objects (O).Shape;
      New_S : Shape_Id;
      Used  : Natural := 0;
   begin
      for K in reverse 1 .. N loop
         Keys (K) := S;
         S := H.Shapes (S).Parent;
      end loop;
      Root (H, H.Objects (O).Proto, New_S);
      for K of Keys loop
         if H.Slots (First + H.Shapes (K).Slot).Kind /= Empty then
            declare
               E : constant Shape := H.Shapes (K);
            begin
               Add_Key (H, New_S, E.Key, E.Enumerable, E.Writable, E.Configurable, E.Accessor, New_S);
               if New_S = 0 then
                  return;
               end if;
            end;
         end if;
      end loop;
      for K in 0 .. N - 1 loop
         if H.Slots (First + K).Kind /= Empty then
            H.Slots (First + Used) := H.Slots (First + K);
            Used := Used + 1;
         end if;
      end loop;
      Touch (H, O);
      H.Objects (O).Shape := New_S;
   end Compact;

   --  Key is an integer (of at most 9 digits): such keys are listed in their
   --  own order, not in the order they were added.
   function Is_Integer_Key (H : Store; Key : Atom) return Boolean is
      L : constant Natural := Length (H, Key);
   begin
      return L in 1 .. 9 and then (L = 1 or else Unit (H, Key, 1) /= Character'Pos ('0'))
        and then (for all K in 1 .. L => Unit (H, Key, K) in Character'Pos ('0') .. Character'Pos ('9'));
   end Is_Integer_Key;

   procedure Add_Own (H : in out Store; O : Object_Id; Key : Atom; V : Value;
                      Enumerable : Boolean := True; Writable : Boolean := True; Configurable : Boolean := True;
                      Accessor : Boolean := False) is
      S : Shape_Id;
   begin
      if O not in 1 .. H.Obj_Count then
         return;
      end if;
      if H.Objects (O).Shape = 0 then
         declare
            R : Shape_Id;
         begin
            Root (H, H.Objects (O).Proto, R);
            H.Objects (O).Shape := R;
         end;
      end if;
      if H.Shapes (H.Objects (O).Shape).Count > 0 then
         --  A deleted integer key comes back where it was: no order to keep.
         Find_Key (H, H.Objects (O).Shape, Key, S);
         if S /= 0 and then H.Shapes (S).Enumerable = Enumerable and then H.Shapes (S).Writable = Writable
           and then H.Shapes (S).Configurable = Configurable and then H.Shapes (S).Accessor = Accessor
           and then H.Slots (H.Objects (O).Slots + H.Shapes (S).Slot).Kind = Empty
           and then Is_Integer_Key (H, Key)
         then
            Touch (H, O);
            H.Slots (H.Objects (O).Slots + H.Shapes (S).Slot) := V;
            return;
         end if;
         --  Full, and half of it deleted: make room before growing.
         if H.Shapes (H.Objects (O).Shape).Count = H.Objects (O).Capacity then
            declare
               First : constant Slot_Index := H.Objects (O).Slots;
               Gone  : Natural := 0;
            begin
               for K in First .. First + H.Objects (O).Capacity - 1 loop
                  Gone := Gone + Boolean'Pos (H.Slots (K).Kind = Empty);
               end loop;
               if 2 * Gone >= H.Objects (O).Capacity then
                  Compact (H, O);
               end if;
            end;
         end if;
      end if;
      Add_Key (H, H.Objects (O).Shape, Key, Enumerable, Writable, Configurable, Accessor, S);
      if S /= 0 then
         Add_Shaped (H, O, S, V);
      end if;
   end Add_Own;

   procedure Add_Shaped (H : in out Store; O : Object_Id; S : Shape_Id; V : Value) is
      Used : constant Natural := H.Shapes (S).Slot;
   begin
      if Used = H.Objects (O).Capacity then
         --  Grow: twice the room, the slots copied (the old are left).
         declare
            New_Cap : constant Natural := (if Used = 0 then 4 else 2 * Used);
            First   : Slot_Index;
         begin
            if H.Objects (O).Slots /= 0 and then H.Objects (O).Slots + Used - 1 = H.Slot_Count
              and then New_Cap - Used <= Max_Slots - H.Slot_Count
            then
               --  The object's slots end the pool: grow in place.
               H.Slot_Count := H.Slot_Count + (New_Cap - Used);
               H.Due := H.Due or else H.Slot_Count > H.Slot_Limit;
               H.Objects (O).Capacity := New_Cap;
            else
               Reserve (H, New_Cap, First);
               if First = 0 then
                  return;
               end if;
               for K in 0 .. Used - 1 loop
                  H.Slots (First + K) := H.Slots (H.Objects (O).Slots + K);
               end loop;
               H.Objects (O).Slots := First;
               H.Objects (O).Capacity := New_Cap;
            end if;
         end;
      end if;
      Touch (H, O);
      H.Slots (H.Objects (O).Slots + Used) := V;
      H.Objects (O).Shape := S;
   end Add_Shaped;

   procedure Put_Own (H : in out Store; O : Object_Id; Key : Atom; V : Value;
                      Enumerable : Boolean := True; Writable : Boolean := True; Configurable : Boolean := True) is
      Slot : Slot_Index;
      E    : Shape_Id;
   begin
      Find_Own (H, O, Key, Slot, E);
      if Slot /= 0 then
         H.Slots (Slot) := V;
         if H.Shapes (E).Accessor then
            --  V is not an accessor's pair: a data property from now on.
            Set_Attributes (H, O, Key, Enumerable, Writable, Configurable, False);
         end if;
      else
         Add_Own (H, O, Key, V, Enumerable, Writable, Configurable);
      end if;
   end Put_Own;

   ------------------------------------------------------------------------
   --  Elements
   ------------------------------------------------------------------------

   function Element (H : Store; O : Object_Id; K : Natural) return Value is
     (if O in 1 .. H.Obj_Count and then K < H.Objects (O).Length and then K < H.Objects (O).Elem_Cap
      then H.Slots (H.Objects (O).Elements + K) else Empty_Value);

   procedure Grow_Elements (H : in out Store; O : Object_Id; Need : Natural) is
      Cap   : constant Natural := H.Objects (O).Elem_Cap;
      First : Slot_Index;
   begin
      if Need <= Cap then
         return;
      end if;
      declare
         New_Cap : constant Natural := Natural'Max (Need, Natural'Max (8, 2 * Cap));
      begin
         if H.Objects (O).Elements /= 0 and then H.Objects (O).Elements + Cap - 1 = H.Slot_Count
           and then New_Cap - Cap <= Max_Slots - H.Slot_Count
         then
            for K in H.Slot_Count + 1 .. H.Slot_Count + (New_Cap - Cap) loop
               H.Slots (K) := Empty_Value;
            end loop;
            H.Slot_Count := H.Slot_Count + (New_Cap - Cap);
            H.Due := H.Due or else H.Slot_Count > H.Slot_Limit;
         else
            Reserve (H, New_Cap, First);
            if First = 0 then
               return;
            end if;
            for K in 0 .. Natural'Min (Cap, H.Objects (O).Length) - 1 loop
               H.Slots (First + K) := H.Slots (H.Objects (O).Elements + K);
            end loop;
            H.Objects (O).Elements := First;
         end if;
         H.Objects (O).Elem_Cap := New_Cap;
      end;
   end Grow_Elements;

   procedure Set_Element (H : in out Store; O : Object_Id; K : Natural; V : Value) is
   begin
      if O not in 1 .. H.Obj_Count then
         return;
      end if;
      if K >= H.Objects (O).Elem_Cap then
         Grow_Elements (H, O, K + 1);
         if H.Full then
            return;
         end if;
      end if;
      --  Past the end, holes: what an array held before it was shortened is
      --  still in the slots after it.
      for J in H.Objects (O).Length .. K - 1 loop
         H.Slots (H.Objects (O).Elements + J) := Empty_Value;
      end loop;
      H.Slots (H.Objects (O).Elements + K) := V;
      if K >= H.Objects (O).Length then
         H.Objects (O).Length := K + 1;
      end if;
   end Set_Element;

   procedure Set_Length (H : in out Store; O : Object_Id; L : Natural) is
      Old : Natural;
   begin
      if O not in 1 .. H.Obj_Count then
         return;
      end if;
      Old := H.Objects (O).Length;
      if L > H.Objects (O).Elem_Cap then
         Grow_Elements (H, O, L);
         if H.Full then
            return;
         end if;
      end if;
      for K in Old .. L - 1 loop
         H.Slots (H.Objects (O).Elements + K) := Empty_Value;
      end loop;
      H.Objects (O).Length := L;
   end Set_Length;

   procedure New_Context (H : in out Store; Parent : Context_Id; Count : Natural; C : out Context_Id) is
      First : Slot_Index := 0;
   begin
      C := 0;
      if Count > 0 then
         Reserve (H, Count, First, Undefined_Value);
         if First = 0 then
            return;
         end if;
      end if;
      Take (H.Ctx_Run, H.Ctx_Marks, H.Ctx_Count, C);
      if C = 0 then
         H.Full := True;
         return;
      end if;
      if C > Max_Contexts / 4 * 3 and then H.Slot_Limit < Max_Slots - Slot_Margin then
         H.Due := True;
      end if;
      H.Contexts (C) := (Parent => Parent, Slots => First, Count => Count);
   end New_Context;

   procedure Reserve_Slots (H : in out Store; N : Natural; First : out Slot_Index) is
   begin
      Reserve (H, N, First);
   end Reserve_Slots;

end Interpres.Heap;
