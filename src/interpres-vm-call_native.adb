with Ada.Unchecked_Deallocation;
with Ada.Calendar;
with Ada.Real_Time;
with Ada.Numerics.Long_Elementary_Functions;
with Ada.Wide_Characters.Handling;

separate (Interpres.VM)
procedure Call_Native
  (Id : Native_Id; This : Value; First : Natural; Argc : Natural; Construct : Boolean; R : out Value)
is
   use Ada.Numerics.Long_Elementary_Functions;

   type Units_Access is access Unit_Array;
   type Piece_List is array (Positive range <>) of Units_Access;
   procedure Free is new Ada.Unchecked_Deallocation (Unit_Array, Units_Access);

   procedure Free_All (L : in out Piece_List) is
   begin
      for P of L loop
         Free (P);
      end loop;
   end Free_All;

   Nothing : constant Unit_Array (1 .. 0) := [others => 0];

   function Arg (K : Positive) return Value is
     (if K <= Argc then Stack (First + K - 1) else Undefined_Value);

   function Arg_Number (K : Positive) return Long_Float is
      V : Value;
   begin
      To_Number (Arg (K), V);
      return LF (V);
   end Arg_Number;

   function Arg_String (K : Positive) return String_Id is
      S : String_Id;
   begin
      To_String (Arg (K), S);
      return S;
   end Arg_String;

   --  ToIntegerOrInfinity, clamped.
   function To_Integer (X : Long_Float) return Long_Long_Integer is
   begin
      if X /= X then
         return 0;
      elsif X > 9.0E15 then
         return 9_000_000_000_000_000;
      elsif X < -9.0E15 then
         return -9_000_000_000_000_000;
      else
         return Long_Long_Integer (Long_Float'Truncation (X));
      end if;
   end To_Integer;

   function Arg_Integer (K : Positive; Default : Long_Long_Integer := 0) return Long_Long_Integer is
     (if Arg (K).Kind in Undefined | Empty then Default else To_Integer (Arg_Number (K)));

   --  A relative index (slice, splice, at ...) within 0 .. Len.
   function Relative (X : Long_Long_Integer; Len : Natural) return Natural is
     (if X < 0 then Natural (Long_Long_Integer'Max (0, Long_Long_Integer (Len) + X))
      else Natural (Long_Long_Integer'Min (X, Long_Long_Integer (Len))));

   function Is_Iterable (V : Value) return Boolean is
      F : Value;
   begin
      if V.Kind /= Object_Value then
         return False;
      elsif H.Objects (Oid (V)).Class in Array_Object | Arguments_Object | Iterator_Object then
         return True;
      end if;
      Get (V, A_Iterator, F);
      return not Pending and then Is_Callable (F);
   end Is_Iterable;

   function Iter_Result (V : Value; Done : Boolean) return Value is
      O : Object_Id;
   begin
      New_Object (H.all, Ordinary, Object_Proto, O);
      Put (O, A_Value, V);
      Put (O, A_Done, Bool (Done));
      return Obj (O);
   end Iter_Result;

   --  One element of Promise.all, allSettled or any settled: when none
   --  is left, the whole settles.
   procedure All_Done (St : Object_Id; Kind : Natural) is
      P : constant Object_Id := H.Objects (St).Home;
   begin
      H.Objects (St).Length := H.Objects (St).Length - 1;
      if H.Objects (St).Length = 0 then
         if Kind = 3 then
            declare
               E : constant Value := Make_Error (Error_Proto, "All promises were rejected");
            begin
               Put (Oid (E), Atom_Of ("name"), New_String ("AggregateError"));
               Put (Oid (E), Atom_Of ("errors"), Obj (H.Objects (St).Target));
               Reject_Promise (P, E);
            end;
         else
            Resolve_Promise (P, Obj (H.Objects (St).Target));
         end if;
      end if;
   end All_Done;

   function Index_Atom (K : Natural) return Atom is (Number_Atom (Num (Long_Float (K)).P));

   --  Every own key, strings (array indexes and length too) then symbols.
   procedure All_Own_Keys (O : Object_Id; Keys : out Object_Id) is
   begin
      New_Array (0, Keys);
      Own_Keys (O, Keys, Enumerable_Only => False, With_Length => H.Objects (O).Class = Array_Object);
      Own_Keys (O, Keys, Enumerable_Only => False, Filter => Symbols_Only);
   end All_Own_Keys;

   --  Object.defineProperties (O, Props).
   procedure Define_All (O : Object_Id; Props : Value) is
      Keys : Object_Id;
      K    : Atom;
      D    : Value;
      Ok   : Boolean;
   begin
      if Props.Kind /= Object_Value then
         if Props.Kind in Undefined | Null_Kind then
            Throw_Type ("Cannot convert undefined or null to object");
         end if;
         return;
      end if;
      New_Array (0, Keys);
      Own_Keys (Oid (Props), Keys, Filter => Strings_And_Symbols);
      for J in 0 .. H.Objects (Keys).Length - 1 loop
         exit when Pending;
         To_Key (Element (H.all, Keys, J), K);
         Get (Props, K, D);
         if not Pending then
            if D.Kind /= Object_Value then
               Throw_Type ("Property description must be an object: " & Atom_Text (Type_Name (D)));
               return;
            end if;
            Define_Own (O, K, D, Ok, Throw => True);
         end if;
      end loop;
   end Define_All;

   function This_Object return Object_Id is
   begin
      if This.Kind = Object_Value then
         return Oid (This);
      end if;
      Throw_Type ("Cannot convert undefined or null to object");
      return 0;
   end This_Object;

   function This_String return String_Id is
      S : String_Id;
   begin
      if This.Kind in Undefined | Null_Kind then
         Throw_Type ("String.prototype method called on null or undefined");
         return A_Empty;
      end if;
      if This.Kind = Object_Value and then H.Objects (Oid (This)).Class = String_Object then
         return Sid (H.Objects (Oid (This)).This_Value);
      end if;
      To_String (This, S);
      return S;
   end This_String;

   function This_Number return Long_Float is
   begin
      if This.Kind = Number_Value then
         return LF (This);
      elsif This.Kind = Object_Value and then H.Objects (Oid (This)).Class = Number_Object then
         return LF (H.Objects (Oid (This)).This_Value);
      end if;
      Throw_Type ("Number.prototype method called on a non-number");
      return 0.0;
   end This_Number;

   --  LengthOfArrayLike, but for no more than Longest: what it really is
   --  then is in Full_Length.
   Longest     : constant := 100_000_000;
   Full_Length : Long_Float := 0.0;

   function Length_Of (O : Object_Id) return Natural is
      V : Value;
   begin
      if H.Objects (O).Class in Array_Object | Arguments_Object then
         return H.Objects (O).Length;
      end if;
      Get (Obj (O), A_Length, V);
      if V.Kind /= Number_Value then
         declare
            T : constant Value := V;
         begin
            To_Number (T, V);
         end;
      end if;
      if Pending then
         return 0;
      end if;
      Full_Length := LF (V);
      return Natural (Long_Long_Integer'Max (0, Long_Long_Integer'Min (To_Integer (LF (V)), Longest)));
   end Length_Of;

   function Key_Of (K : Natural) return Atom is
     (Number_String (Interpres.Doubles.From_Integer (Long_Long_Integer (K))));

   --  Set element K, straight into a plain array's elements (as Set_Keyed).
   procedure Set_Index (O : Object_Id; K : Natural; V : Value) is
      X : Object renames H.Objects (O);
   begin
      if X.Class = Array_Object and then X.Extensible and then not X.Index_Props and then K < X.Length then
         H.Slots (X.Elements + K) := V;
      else
         Set (Obj (O), Key_Of (K), V, True);
      end if;
   end Set_Index;

   function Get_Index (O : Object_Id; K : Natural) return Value is
      V : Value;
   begin
      if H.Objects (O).Class in Array_Object | Arguments_Object then
         V := Element (H.all, O, K);
         if V.Kind /= Empty then
            return V;
         end if;
         if (H.Objects (O).Proto = Array_Proto or else H.Objects (O).Proto = Object_Proto)
           and then not H.Objects (O).Index_Props
         then
            return Undefined_Value;
         end if;
      end if;
      declare
         A : Atom;
      begin
         A := Index_Atom (K);
         Get (Obj (O), A, V);
      end;
      return V;
   end Get_Index;

   function Has_Index (O : Object_Id; K : Natural) return Boolean is
   begin
      if H.Objects (O).Class in Array_Object | Arguments_Object then
         if K < H.Objects (O).Length and then Element (H.all, O, K).Kind /= Empty then
            return True;
         elsif not H.Objects (O).Index_Props then
            return False;
         end if;
      end if;
      declare
         A : Atom;
      begin
         A := Index_Atom (K);
         return Has_Property (O, A);
      end;
   end Has_Index;

   function Index_Value (K : Natural) return Value is (Int_Value (Long_Long_Integer (K)));

   function Need_Callable (F : Value) return Boolean is
   begin
      if not Is_Callable (F) then
         Throw_Type (Atom_Text (Type_Name (F)) & " is not a function");
         return False;
      end if;
      return True;
   end Need_Callable;

   function Unit_String (S : String) return Unit_Array is
      U : Unit_Array (1 .. S'Length);
   begin
      for K in S'Range loop
         U (K - S'First + 1) := Character'Pos (S (K));
      end loop;
      return U;
   end Unit_String;

   function Number_Units (X : Long_Float) return Unit_Array is (Unit_String (Number_Text (To_Bits (X))));

   function Index_In (Hay, Needle : Unit_Array; From : Natural) return Integer is
   begin
      if Needle'Length = 0 then
         return Natural'Min (From, Hay'Length);
      end if;
      if Needle'Length > Hay'Length then
         return -1;
      end if;
      for K in From .. Hay'Length - Needle'Length loop
         if Hay (Hay'First + K) = Needle (Needle'First)
           and then (Needle'Length = 1 or else Hay (Hay'First + K .. Hay'First + K + Needle'Length - 1) = Needle)
         then
            return K;
         end if;
      end loop;
      return -1;
   end Index_In;

   function Last_Index_In (Hay, Needle : Unit_Array; From : Natural) return Integer is
   begin
      if Needle'Length > Hay'Length then
         return -1;
      end if;
      for K in reverse 0 .. Natural'Min (From, Hay'Length - Needle'Length) loop
         if Hay (Hay'First + K .. Hay'First + K + Needle'Length - 1) = Needle then
            return K;
         end if;
      end loop;
      return -1;
   end Last_Index_In;

   function Is_White (C : Code_Unit) return Boolean renames Is_Space;

   ------------------------------------------------------------------------
   --  util.inspect, as console.log prints it (Node's rules, the common part)
   ------------------------------------------------------------------------

   Current_Depth : Natural := 0;

   function Quote (U : Unit_Array) return Unit_Array is
      Has_Single : constant Boolean := (for some C of U => C = Character'Pos ('''));
      Has_Double : constant Boolean := (for some C of U => C = Character'Pos ('"'));
      Has_Back   : constant Boolean := (for some C of U => C = Character'Pos ('`'));
      Q : constant Code_Unit :=
        (if not Has_Single then Character'Pos (''')
         elsif not Has_Double then Character'Pos ('"')
         elsif not Has_Back then Character'Pos ('`') else Character'Pos ('''));
      Out_U : Unit_Array (1 .. U'Length * 4 + 2);
      N     : Natural := 1;

      procedure Add (S : String) is
      begin
         for C of S loop
            N := N + 1;
            Out_U (N) := Character'Pos (C);
         end loop;
      end Add;
      Hex : constant String := "0123456789ABCDEF";
   begin
      Out_U (1) := Q;
      for C of U loop
         if C = Q then
            Add ("\" & Character'Val (Q));
         elsif C = 10 then
            Add ("\n");
         elsif C = 9 then
            Add ("\t");
         elsif C = 13 then
            Add ("\r");
         elsif C = 8 then
            Add ("\b");
         elsif C = 12 then
            Add ("\f");
         elsif C = 11 then
            Add ("\v");
         elsif C = 92 then
            Add ("\\");
         elsif C < 32 or else C = 127 then
            Add ("\x" & Hex (Natural (C / 16) + 1) & Hex (Natural (C mod 16) + 1));
         else
            N := N + 1;
            Out_U (N) := C;
         end if;
      end loop;
      N := N + 1;
      Out_U (N) := Q;
      return Out_U (1 .. N);
   end Quote;

   function Is_Identifier (U : Unit_Array) return Boolean is
   begin
      if U'Length = 0 then
         return False;
      end if;
      for K in U'Range loop
         if not (U (K) in 65 .. 90 | 97 .. 122 | 95 | 36 or else (K > U'First and then U (K) in 48 .. 57)) then
            return False;
         end if;
      end loop;
      return True;
   end Is_Identifier;

   function Function_Name (O : Object_Id) return Unit_Array is
      V     : Value;
      Found : Boolean;
   begin
      Get_Own (O, A_Name, Obj (O), V, Found);
      if V.Kind = String_Value then
         return Units (Sid (V));
      end if;
      return Nothing;
   end Function_Name;

   --  The constructor's name, for an object whose prototype is not Object's.
   function Constructor_Name (O : Object_Id) return Unit_Array is
      P     : constant Object_Id := H.Objects (O).Proto;
      C     : Value;
      Found : Boolean;
   begin
      if P = 0 or else P = Object_Proto or else P = Array_Proto then
         return Nothing;
      end if;
      Get_Own (P, A_Constructor, Obj (P), C, Found);
      if Found and then Is_Callable (C) then
         return Function_Name (Oid (C));
      end if;
      return Nothing;
   end Constructor_Name;

   function Total (L : Piece_List) return Natural is
      N : Natural := 0;
   begin
      for P of L loop
         N := N + P'Length;
      end loop;
      return N;
   end Total;

   function Join (L : Piece_List; Sep : Unit_Array) return Unit_Array is
      Out_U : Unit_Array (1 .. Total (L) + Sep'Length * Natural'Max (0, L'Length - 1));
      N     : Natural := 0;
   begin
      for K in L'Range loop
         if K > L'First then
            Out_U (N + 1 .. N + Sep'Length) := Sep;
            N := N + Sep'Length;
         end if;
         Out_U (N + 1 .. N + L (K)'Length) := L (K).all;
         N := N + L (K)'Length;
      end loop;
      return Out_U;
   end Join;

   function Spaces (N : Natural) return Unit_Array is ([1 .. N => 32]);

   --  Node's groupArrayElements: many short entries in columns.
   function Group (Output : Piece_List; Numbers : Boolean; Indent : Natural) return Piece_List is
      Sep_Space    : constant := 2;
      Total_Length : Natural := 0;
      Max_Length   : Natural := 0;
      Len          : constant Natural := Output'Length;
   begin
      for P of Output loop
         Total_Length := Total_Length + P'Length + Sep_Space;
         Max_Length := Natural'Max (Max_Length, P'Length);
      end loop;
      declare
         Actual_Max : constant Natural := Max_Length + Sep_Space;
      begin
         if Actual_Max * 3 + Indent < 80
           and then (Long_Float (Total_Length) / Long_Float (Actual_Max) > 5.0 or else Max_Length <= 6)
         then
            declare
               Average_Bias : constant Long_Float :=
                 Sqrt (Long_Float (Actual_Max) - Long_Float (Total_Length) / Long_Float (Len));
               Biased_Max   : constant Long_Float := Long_Float'Max (Long_Float (Actual_Max) - 3.0 - Average_Bias, 1.0);
               Columns      : constant Natural :=
                 Natural'Min
                   (Natural'Min
                      (Natural (Long_Float'Rounding (Sqrt (2.5 * Biased_Max * Long_Float (Len)) / Biased_Max)),
                       (80 - Indent) / Actual_Max),
                    Natural'Min (3 * 4, 15));
            begin
               if Columns <= 1 then
                  return Output;
               end if;
               declare
                  Max_Line : array (0 .. Columns - 1) of Natural := [others => 0];
                  Rows     : constant Natural := (Len + Columns - 1) / Columns;
                  Result   : Piece_List (1 .. Rows);
                  Row      : Natural := 0;
                  I        : Natural := 0;
               begin
                  for C in 0 .. Columns - 1 loop
                     declare
                        J : Natural := C;
                     begin
                        while J < Len loop
                           Max_Line (C) := Natural'Max (Max_Line (C), Output (Output'First + J)'Length);
                           J := J + Columns;
                        end loop;
                        Max_Line (C) := Max_Line (C) + Sep_Space;
                     end;
                  end loop;
                  while I < Len loop
                     declare
                        Last_J : constant Natural := Natural'Min (I + Columns, Len) - 1;
                        Line   : Unit_Array (1 .. 80 * 4 + Total_Length);
                        N      : Natural := 0;
                     begin
                        for J in I .. Last_J loop
                           declare
                              P       : constant Unit_Array := Output (Output'First + J).all;
                              Cell    : constant Unit_Array := (if J < Last_J then P & Unit_String (", ") else P);
                              Width   : constant Natural :=
                                (if J < Last_J then Max_Line (J - I) else Max_Line (J - I) - Sep_Space);
                              Pad     : constant Natural := Natural'Max (0, Width - Cell'Length);
                           begin
                              if Numbers then
                                 Line (N + 1 .. N + Pad) := Spaces (Pad);
                                 N := N + Pad;
                                 Line (N + 1 .. N + Cell'Length) := Cell;
                                 N := N + Cell'Length;
                              else
                                 Line (N + 1 .. N + Cell'Length) := Cell;
                                 N := N + Cell'Length;
                                 if J < Last_J then
                                    Line (N + 1 .. N + Pad) := Spaces (Pad);
                                    N := N + Pad;
                                 end if;
                              end if;
                           end;
                        end loop;
                        Row := Row + 1;
                        Result (Row) := new Unit_Array'(Line (1 .. N));
                        I := Last_J + 1;
                     end;
                  end loop;
                  return Result;
               end;
            end;
         end if;
      end;
      return Output;
   end Group;

   function Reduce (Output : Piece_List; Prefix, Open, Close : Unit_Array; Depth : Natural; Indent : Natural;
                    Grouped : Boolean) return Unit_Array
   is
      Base : constant Unit_Array := (if Prefix'Length > 0 then Prefix & Unit_String (" ") else Nothing);
   begin
      if Current_Depth - Depth < 3 and then not Grouped then
         declare
            Start : constant Natural := Output'Length + Indent + Open'Length + Prefix'Length + 10;
            Tot   : Natural := Output'Length + Start;
            Fits  : Boolean := Tot + Output'Length <= 80;
         begin
            if Fits then
               for P of Output loop
                  Tot := Tot + P'Length;
                  if Tot > 80 then
                     Fits := False;
                     exit;
                  end if;
               end loop;
            end if;
            if Fits then
               declare
                  J : constant Unit_Array := Join (Output, Unit_String (", "));
               begin
                  if not (for some C of J => C = 10) then
                     return Base & Open & Unit_String (" ") & J & Unit_String (" ") & Close;
                  end if;
               end;
            end if;
         end;
      end if;
      declare
         Ind : constant Unit_Array := [1 => 10] & Spaces (Indent);
      begin
         return Base & Open & Ind & Spaces (2) & Join (Output, Unit_String (",") & Ind & Spaces (2)) & Ind & Close;
      end;
   end Reduce;

   function Inspect (V : Value; Depth : Natural; Top : Boolean; Indent : Natural) return Unit_Array;

   function Error_Label (O : Object_Id) return Unit_Array is
      N, M   : Value;
      SN, SM : String_Id;
   begin
      Get (Obj (O), A_Name, N);
      Get (Obj (O), A_Message, M);
      To_String (N, SN);
      To_String (M, SM);
      Pending := False;
      if Length (H.all, SM) > 0 then
         return Units (SN) & Unit_String (": ") & Units (SM);
      end if;
      return Units (SN);
   end Error_Label;

   function Inspect_Object (O : Object_Id; Depth : Natural; Indent : Natural) return Unit_Array is
      X       : constant Object := H.Objects (O);
      Is_Arr  : constant Boolean := X.Class in Array_Object | Arguments_Object;
      Is_Fn   : constant Boolean := X.Class in Script_Function | Native_Function | Bound_Function;
      Is_Coll : constant Boolean := X.Class in Map_Object | Set_Object;
      Is_Weak : constant Boolean := X.Class in Weak_Map_Object | Weak_Set_Object;
      Keys    : Object_Id;
      Ctor    : constant Unit_Array := Constructor_Name (O);
   begin
      New_Array (0, Keys);
      if not Is_Arr then
         Own_Keys (O, Keys, Filter => Strings_And_Symbols);
      else
         --  An array's own non-index keys.
         declare
            All_Keys : Object_Id;
         begin
            New_Array (0, All_Keys);
            Own_Keys (O, All_Keys);
            for K in 0 .. H.Objects (All_Keys).Length - 1 loop
               if Index_Of_String (Sid (Element (H.all, All_Keys, K))) < 0 then
                  Push (Keys, Element (H.all, All_Keys, K));
               end if;
            end loop;
         end;
      end if;
      declare
         NK     : constant Natural := H.Objects (Keys).Length;
         Label  : constant Unit_Array :=
           (if Is_Fn and then X.Is_Class then
              Unit_String ("[class ")
              & (if Function_Name (O)'Length > 0 then Function_Name (O) else Unit_String ("(anonymous)"))
              & (if X.Proto /= 0 and then X.Proto /= Function_Proto and then Is_Callable (Obj (X.Proto))
                 then Unit_String (" extends ") & Function_Name (X.Proto) else Nothing)
              & Unit_String ("]")
            elsif Is_Fn then
              (if Function_Name (O)'Length > 0 then Unit_String ("[Function: ") & Function_Name (O) & Unit_String ("]")
               else Unit_String ("[Function (anonymous)]"))
            elsif X.Class = Error_Object then Error_Label (O)
            else Nothing);
      begin
         if X.Class = RegExp_Object and then NK = 0 then
            declare
               V : Value;
            begin
               Regexp_Native (N_RegExp_To_String, Obj (O), 1, 0, False, V);
               return (if V.Kind = String_Value then Units (Sid (V)) else Nothing);
            end;
         end if;
         if X.Class = Date_Object and then NK = 0 then
            declare
               V : Value;
            begin
               Date_Native (N_Date_To_JSON, Obj (O), 1, 0, False, V);
               return (if V.Kind = String_Value then Units (Sid (V)) else Unit_String ("Invalid Date"));
            end;
         end if;
         if Is_Fn and then NK = 0 then
            return Label;
         end if;
         if X.Class = Error_Object and then NK = 0 then
            return Label;
         end if;
         if Depth > 2 then
            return (if Is_Arr then Unit_String ("[Array]")
                    elsif Ctor'Length > 0 then Unit_String ("[") & Ctor & Unit_String ("]")
                    else Unit_String ("[Object]"));
         end if;
         Current_Depth := Depth;
         declare
            Entries  : constant Natural := (if Is_Coll then H.Objects (X.Target).Length else 0);
            Elements : constant Natural := (if Is_Arr then X.Length else 0);
            Shown    : constant Natural := Natural'Min (Elements, 100);
            Max      : constant Natural := Shown + NK + Entries + 2;
            Output   : Piece_List (1 .. Max);
            N        : Natural := 0;
            Holes    : Natural := 0;
            All_Num  : Boolean := True;
            Index_Pieces : Natural := 0;

            procedure Flush_Holes is
            begin
               if Holes > 0 then
                  N := N + 1;
                  Output (N) := new Unit_Array'(Unit_String ("<"
                    & Natural'Image (Holes) (2 .. Natural'Image (Holes)'Last)
                                                & " empty item" & (if Holes > 1 then "s" else "") & ">"));
                  Holes := 0;
                  All_Num := False;
               end if;
            end Flush_Holes;
         begin
            for K in 0 .. Shown - 1 loop
               declare
                  E : constant Value := Element (H.all, O, K);
               begin
                  if E.Kind = Empty then
                     Holes := Holes + 1;
                  else
                     Flush_Holes;
                     if E.Kind /= Number_Value then
                        All_Num := False;
                     end if;
                     N := N + 1;
                     Output (N) := new Unit_Array'(Inspect (E, Depth + 1, False, Indent + 2));
                  end if;
               end;
            end loop;
            Flush_Holes;
            for K in 0 .. Entries - 1 loop
               declare
                  KV : constant Value := Element (H.all, X.Target, K);
               begin
                  if KV.Kind /= Empty then
                     N := N + 1;
                     Output (N) := new Unit_Array'
                       (Inspect (KV, Depth + 1, False, Indent + 2)
                        & (if X.Home /= 0
                           then Unit_String (" => ") & Inspect (Element (H.all, X.Home, K), Depth + 1, False,
                             Indent + 2)
                           else Nothing));
                  end if;
               end;
            end loop;
            if Is_Weak then
               N := N + 1;
               Output (N) := new Unit_Array'(Unit_String ("<items unknown>"));
            end if;
            if Elements > Shown then
               N := N + 1;
               Output (N) := new Unit_Array'(Unit_String ("... "
                 & Natural'Image (Elements - Shown) (2 .. Natural'Image (Elements - Shown)'Last)
                                                          & " more item" & (if Elements - Shown > 1 then "s" else "")));
            end if;
            Index_Pieces := N;
            for K in 0 .. NK - 1 loop
               declare
                  KE  : constant Value := Element (H.all, Keys, K);
                  Key : constant String_Id :=
                    (if KE.Kind = Symbol_Value then Symbols (Natural (KE.P)).Key else Sid (KE));
                  KU  : constant Unit_Array :=
                    (if KE.Kind = Symbol_Value then Unit_String (Symbol_Text (Natural (KE.P)))
                     else Units (Key));
                  PV  : Value;
                  Slot : Slot_Index;
                  E    : Shape_Id;
               begin
                  Find_Own (H.all, O, Key, Slot, E);
                  N := N + 1;
                  if Slot /= 0 and then H.Shapes (E).Accessor then
                     declare
                        Pair : constant Object_Id := Oid (H.Slots (Slot));
                        G    : constant Boolean := H.Objects (Pair).Target /= 0;
                        S2   : constant Boolean := H.Objects (Pair).Home /= 0;
                     begin
                        Output (N) := new Unit_Array'((if KE.Kind = Symbol_Value
                          or else Is_Identifier (KU) then KU else Quote (KU))
                                                      & Unit_String (": ")
                                                      & Unit_String ((if G and S2 then "[Getter/Setter]"
                                                                      elsif G then "[Getter]" else "[Setter]")));
                     end;
                  else
                     Get (Obj (O), Key, PV);
                     Pending := False;
                     Output (N) := new Unit_Array'((if KE.Kind = Symbol_Value
                       or else Is_Identifier (KU) then KU else Quote (KU))
                                                   & Unit_String (": ") & Inspect (PV, Depth + 1, False, Indent + 2));
                  end if;
               end;
            end loop;
            declare
               Open    : constant Unit_Array := (if Is_Arr then Unit_String ("[") else Unit_String ("{"));
               Close   : constant Unit_Array := (if Is_Arr then Unit_String ("]") else Unit_String ("}"));
               Prefix  : constant Unit_Array :=
                 (if Is_Fn or else X.Class = Error_Object then Label
                  elsif X.Proto = 0 and then not Is_Arr then Unit_String ("[Object: null prototype]")
                  elsif X.Class = Arguments_Object then Unit_String ("[Arguments]")
                  elsif Is_Coll then Ctor & Unit_String ("(" & Natural'Image (X.Size) (2 .. Natural'Image (X.Size)'Last)
                                                           & ")")
                  else Ctor);
            begin
               if N = 0 then
                  return (if Prefix'Length > 0 then Prefix & Unit_String (" ") else Nothing) & Open & Close;
               end if;
               if Is_Arr and then N > 6 and then Index_Pieces = N then
                  declare
                     G : Piece_List := Group (Output (1 .. N), All_Num, Indent);
                  begin
                     return R : constant Unit_Array :=
                       Reduce (G, Prefix, Open, Close, Depth, Indent, G'Length /= N)
                     do
                        if G (G'First) /= Output (1) then
                           Free_All (G);        --  rows of its own, not Output itself
                        end if;
                        Free_All (Output (1 .. N));
                     end return;
                  end;
               end if;
               return R : constant Unit_Array :=
                 Reduce (Output (1 .. N), Prefix, Open, Close, Depth, Indent, False)
               do
                  Free_All (Output (1 .. N));
               end return;
            end;
         end;
      end;
   end Inspect_Object;

   function Inspect (V : Value; Depth : Natural; Top : Boolean; Indent : Natural) return Unit_Array is
   begin
      case V.Kind is
         when Undefined | Empty => return Unit_String ("undefined");
         when Null_Kind => return Unit_String ("null");
         when Boolean_Value => return Unit_String ((if V.P /= 0 then "true" else "false"));
         when Number_Value =>
            if V.P = Interpres.Doubles.Negative_Zero then
               return Unit_String ("-0");
            end if;
            return Unit_String (Number_Text (V.P));
         when String_Value =>
            return (if Top then Units (Sid (V)) else Quote (Units (Sid (V))));
         when Symbol_Value =>
            return Unit_String (Symbol_Text (Natural (V.P)));
         when BigInt_Value =>
            return Unit_String (Interpres.Bignum.Image (Big_Of (V)) & "n");
         when Object_Value =>
            return Inspect_Object (Oid (V), Depth, Indent);
      end case;
   end Inspect;

   procedure Console_Log is
      Line : Units_Access := new Unit_Array'(Nothing);
      K    : Positive := 1;

      procedure Append (U : Unit_Array) is
         Old : Units_Access := Line;
      begin
         Line := new Unit_Array'(Old.all & U);
         Free (Old);
      end Append;
   begin
      --  A format string: %s %d %i %f %o %O %j %%.
      if Argc >= 1 and then Arg (1).Kind = String_Value then
         declare
            F : constant Unit_Array := Units (Sid (Arg (1)));
            I : Positive := F'First;
            Next : Positive := 2;
         begin
            if (for some C of F => C = Character'Pos ('%')) and then Argc >= 2 then
               while I <= F'Last loop
                  if F (I) = Character'Pos ('%') and then I < F'Last then
                     declare
                        C : constant Character := Character'Val (F (I + 1));
                     begin
                        if C = '%' then
                           Append ([1 => F (I)]);
                           I := I + 2;
                        elsif C in 's' | 'd' | 'i' | 'f' | 'o' | 'O' | 'j' | 'c' and then Next <= Argc then
                           declare
                              A : constant Value := Arg (Next);
                           begin
                              Next := Next + 1;
                              case C is
                                 when 's' =>
                                    if A.Kind = String_Value then
                                       Append (Units (Sid (A)));
                                    else
                                       Append (Inspect (A, 1, False, 0));
                                    end if;
                                 when 'd' | 'i' =>
                                    declare
                                       N : Value;
                                    begin
                                       To_Number (A, N);
                                       Pending := False;
                                       Append (Number_Units ((if C = 'i' then Long_Float'Truncation (LF (N))
                                                              else LF (N))));
                                    end;
                                 when 'f' =>
                                    Append (Number_Units (Arg_Number (Next - 1)));
                                 when 'c' =>
                                    null;
                                 when others =>
                                    Append (Inspect (A, 0, False, 0));
                              end case;
                           end;
                           I := I + 2;
                        else
                           Append ([1 => F (I)]);
                           I := I + 1;
                        end if;
                     end;
                  else
                     Append ([1 => F (I)]);
                     I := I + 1;
                  end if;
               end loop;
               K := Next;
               for J in K .. Argc loop
                  Append (Unit_String (" "));
                  Append (Inspect (Arg (J), 0, True, 0));
               end loop;
               declare
                  S : String_Id;
               begin
                  Make_String (H.all, Line.all, S);
                  Ada.Text_IO.Put_Line (To_UTF8 (H.all, S));
               end;
               return;
            end if;
         end;
      end if;
      for J in 1 .. Argc loop
         if J > 1 then
            Append (Unit_String (" "));
         end if;
         Current_Depth := 0;
         Append (Inspect (Arg (J), 0, True, 0));
      end loop;
      declare
         S : String_Id;
      begin
         Make_String (H.all, Line.all, S);
         Ada.Text_IO.Put_Line (To_UTF8 (H.all, S));
      end;
      Free (Line);
   end Console_Log;

   ------------------------------------------------------------------------
   --  JSON
   ------------------------------------------------------------------------

   function JSON_Quote (U : Unit_Array) return Unit_Array is
      Out_U : Unit_Array (1 .. U'Length * 6 + 2);
      N     : Natural := 1;
      Hex   : constant String := "0123456789abcdef";

      procedure Add (S : String) is
      begin
         for C of S loop
            N := N + 1;
            Out_U (N) := Character'Pos (C);
         end loop;
      end Add;
   begin
      Out_U (1) := Character'Pos ('"');
      for K in U'Range loop
         declare
            C : constant Code_Unit := U (K);
         begin
            case C is
               when 34 => Add ("\""");
               when 92 => Add ("\\");
               when 8 => Add ("\b");
               when 12 => Add ("\f");
               when 10 => Add ("\n");
               when 13 => Add ("\r");
               when 9 => Add ("\t");
               when 0 .. 7 | 11 | 14 .. 31 =>
                  Add ("\u00" & Hex (Natural (C / 16) + 1) & Hex (Natural (C mod 16) + 1));
               when others =>
                  N := N + 1;
                  Out_U (N) := C;
            end case;
         end;
      end loop;
      N := N + 1;
      Out_U (N) := Character'Pos ('"');
      return Out_U (1 .. N);
   end JSON_Quote;

   JSON_Depth : Natural := 0;

   --  V0 is Holder's property Key, or its element Index (when not -1).
   --  Change: the replacer, when it is a function. Only: an array of the
   --  keys wanted (atoms), when it is a list; else 0.
   procedure Stringify (V0 : Value; Holder : Value; Key : String_Id; Index : Integer; Change : Value;
                        Only : Object_Id; Gap : Unit_Array; Indent : Unit_Array; Out_U : out Units_Access;
                        Skip : out Boolean)
   is
      V : Value := V0;
      function Key_Value return Value is
        (if Index >= 0 then Str (Number_String (Num (Long_Float (Index)).P)) else Str (Key));
   begin
      Skip := False;
      Out_U := null;
      if V.Kind in Object_Value | BigInt_Value then
         declare
            F : Value;
         begin
            Get (V, Atom_Of ("toJSON"), F);
            if not Pending and then Is_Callable (F) then
               declare
                  T : constant Value := V;
               begin
                  Call_Value (F, T, [1 => Key_Value], V);
               end;
            end if;
         end;
      end if;
      if not Pending and then Change.Kind = Object_Value then
         declare
            T : constant Value := V;
         begin
            Call_Value (Change, Holder, [Key_Value, T], V);
         end;
      end if;
      if V.Kind = Object_Value then
         if V.Kind = Object_Value then
            case H.Objects (Oid (V)).Class is
               when Number_Object | String_Object | Boolean_Object | BigInt_Object =>
                  V := H.Objects (Oid (V)).This_Value;
               when others =>
                  null;
            end case;
         end if;
      end if;
      if Pending then
         Skip := True;
         return;
      end if;
      case V.Kind is
         when Null_Kind =>
            Out_U := new Unit_Array'(Unit_String ("null"));
         when Boolean_Value =>
            Out_U := new Unit_Array'(Unit_String ((if V.P /= 0 then "true" else "false")));
         when Number_Value =>
            Out_U := new Unit_Array'((if Interpres.Doubles.Is_Finite (V.P) then Unit_String (Number_Text (V.P))
                                      else Unit_String ("null")));
         when String_Value =>
            Out_U := new Unit_Array'(JSON_Quote (Units (Sid (V))));
         when Undefined | Empty | Symbol_Value =>
            Skip := True;
         when BigInt_Value =>
            Throw_Type ("Do not know how to serialize a BigInt");
            Skip := True;
         when Object_Value =>
            if Is_Callable (V) then
               Skip := True;
               return;
            end if;
            if JSON_Depth > 500 then
               Throw_Type ("Converting circular structure to JSON");
               Skip := True;
               return;
            end if;
            JSON_Depth := JSON_Depth + 1;
            declare
               O      : constant Object_Id := Oid (V);
               Is_Arr : constant Boolean := H.Objects (O).Class = Array_Object;
               Inner  : constant Unit_Array := Indent & Gap;
               Keys   : Object_Id;
               Count  : Natural;
            begin
               if Only = 0 or else Is_Arr then
                  New_Array (0, Keys);
               else
                  Keys := Only;
               end if;
               if not Is_Arr and then Only = 0 then
                  Own_Keys (O, Keys);
               end if;
               Count := (if Is_Arr then H.Objects (O).Length else H.Objects (Keys).Length);
               declare
                  Parts : Piece_List (1 .. Count);
                  N     : Natural := 0;
               begin
                  for K in 0 .. Count - 1 loop
                     declare
                        E    : Value;
                        P    : Units_Access;
                        S    : Boolean;
                        Key  : String_Id := 0;
                     begin
                        if Is_Arr then
                           E := Get_Index (O, K);
                        else
                           Key := Sid (Element (H.all, Keys, K));
                           Get (V, Key, E);
                        end if;
                        if not Pending then
                           Stringify (E, V, Key, (if Is_Arr then K else -1), Change, Only, Gap, Inner, P, S);
                        end if;
                        if Pending then
                           Free_All (Parts (1 .. N));
                           JSON_Depth := JSON_Depth - 1;
                           Skip := True;
                           return;
                        end if;
                        if Is_Arr then
                           N := N + 1;
                           Parts (N) := (if S then new Unit_Array'(Unit_String ("null")) else P);
                        elsif not S then
                           N := N + 1;
                           Parts (N) := new Unit_Array'(JSON_Quote (Units (Key))
                                                        & Unit_String ((if Gap'Length > 0 then ": " else ":")) & P.all);
                           Free (P);
                        end if;
                     end;
                  end loop;
                  declare
                     Open  : constant Unit_Array := Unit_String ((if Is_Arr then "[" else "{"));
                     Close : constant Unit_Array := Unit_String ((if Is_Arr then "]" else "}"));
                  begin
                     if N = 0 then
                        Out_U := new Unit_Array'(Open & Close);
                     elsif Gap'Length = 0 then
                        Out_U := new Unit_Array'(Open & Join (Parts (1 .. N), Unit_String (",")) & Close);
                     else
                        Out_U := new Unit_Array'(Open & [1 => 10] & Inner
                                                 & Join (Parts (1 .. N), Unit_String (",") & [1 => 10] & Inner)
                                                 & [1 => 10] & Indent & Close);
                     end if;
                     Free_All (Parts (1 .. N));
                  end;
               end;
            end;
            JSON_Depth := JSON_Depth - 1;
      end case;
   end Stringify;

   procedure JSON_Parse (Text_U : Unit_Array; Result : out Value) is
      I : Positive := Text_U'First;
      Bad : Boolean := False;

      procedure White is
      begin
         while I <= Text_U'Last and then Text_U (I) in 9 | 10 | 13 | 32 loop
            I := I + 1;
         end loop;
      end White;

      function Peek return Code_Unit is (if I <= Text_U'Last then Text_U (I) else 0);

      procedure Parse_Value (V : out Value; Depth : Natural);

      procedure Parse_String (S : out Value) is
         Buf : Unit_Array (1 .. Text_U'Length);
         N   : Natural := 0;
      begin
         I := I + 1;
         loop
            if I > Text_U'Last then
               Bad := True;
               S := Undefined_Value;
               return;
            end if;
            declare
               C : constant Code_Unit := Text_U (I);
            begin
               if C = 34 then
                  I := I + 1;
                  exit;
               elsif C < 32 then
                  Bad := True;
                  S := Undefined_Value;
                  return;
               elsif C = 92 then
                  if I + 1 > Text_U'Last then
                     Bad := True;
                     S := Undefined_Value;
                     return;
                  end if;
                  declare
                     E : constant Character := Character'Val (Natural'Min (Natural (Text_U (I + 1)), 255));
                  begin
                     I := I + 2;
                     N := N + 1;
                     case E is
                        when '"' => Buf (N) := 34;
                        when '\' => Buf (N) := 92;
                        when '/' => Buf (N) := 47;
                        when 'b' => Buf (N) := 8;
                        when 'f' => Buf (N) := 12;
                        when 'n' => Buf (N) := 10;
                        when 'r' => Buf (N) := 13;
                        when 't' => Buf (N) := 9;
                        when 'u' =>
                           declare
                              X : Natural := 0;
                           begin
                              if I + 3 > Text_U'Last then
                                 Bad := True;
                                 S := Undefined_Value;
                                 return;
                              end if;
                              for K in I .. I + 3 loop
                                 declare
                                    D : constant Code_Unit := Text_U (K);
                                 begin
                                    X := X * 16;
                                    if D in 48 .. 57 then
                                       X := X + Natural (D - 48);
                                    elsif D in 65 .. 70 then
                                       X := X + Natural (D - 55);
                                    elsif D in 97 .. 102 then
                                       X := X + Natural (D - 87);
                                    else
                                       Bad := True;
                                       S := Undefined_Value;
                                       return;
                                    end if;
                                 end;
                              end loop;
                              Buf (N) := Code_Unit (X);
                              I := I + 4;
                           end;
                        when others =>
                           Bad := True;
                           S := Undefined_Value;
                           return;
                     end case;
                  end;
               else
                  N := N + 1;
                  Buf (N) := C;
                  I := I + 1;
               end if;
            end;
         end loop;
         S := New_Units (Buf (1 .. N));
      end Parse_String;

      procedure Parse_Value (V : out Value; Depth : Natural) is
      begin
         V := Undefined_Value;
         White;
         if Depth > 1000 or else I > Text_U'Last then
            Bad := True;
            return;
         end if;
         case Character'Val (Natural'Min (Natural (Peek), 255)) is
            when '{' =>
               declare
                  O : Object_Id;
               begin
                  New_Object (H.all, Ordinary, Object_Proto, O);
                  V := Obj (O);
                  I := I + 1;
                  White;
                  if Peek = Character'Pos ('}') then
                     I := I + 1;
                     return;
                  end if;
                  loop
                     White;
                     if Peek /= 34 then
                        Bad := True;
                        return;
                     end if;
                     declare
                        K : Value;
                        E : Value;
                        A : Atom;
                     begin
                        Parse_String (K);
                        exit when Bad;
                        White;
                        if Peek /= Character'Pos (':') then
                           Bad := True;
                           return;
                        end if;
                        I := I + 1;
                        Parse_Value (E, Depth + 1);
                        exit when Bad;
                        Intern (H.all, Sid (K), A);
                        Put (O, A, E);
                     end;
                     White;
                     if Peek = Character'Pos (',') then
                        I := I + 1;
                     elsif Peek = Character'Pos ('}') then
                        I := I + 1;
                        exit;
                     else
                        Bad := True;
                        return;
                     end if;
                  end loop;
               end;
            when '[' =>
               declare
                  A : Object_Id;
               begin
                  New_Array (0, A);
                  V := Obj (A);
                  I := I + 1;
                  White;
                  if Peek = Character'Pos (']') then
                     I := I + 1;
                     return;
                  end if;
                  loop
                     declare
                        E : Value;
                     begin
                        Parse_Value (E, Depth + 1);
                        exit when Bad;
                        Push (A, E);
                     end;
                     White;
                     if Peek = Character'Pos (',') then
                        I := I + 1;
                     elsif Peek = Character'Pos (']') then
                        I := I + 1;
                        exit;
                     else
                        Bad := True;
                        return;
                     end if;
                  end loop;
               end;
            when '"' =>
               Parse_String (V);
            when 't' | 'f' | 'n' =>
               declare
                  function Word (W : String) return Boolean is
                    (I + W'Length - 1 <= Text_U'Last
                     and then Text_U (I .. I + W'Length - 1) = Unit_String (W));
               begin
                  if Word ("true") then
                     V := True_Value;
                     I := I + 4;
                  elsif Word ("false") then
                     V := False_Value;
                     I := I + 5;
                  elsif Word ("null") then
                     V := Null_Value;
                     I := I + 4;
                  else
                     Bad := True;
                  end if;
               end;
            when '-' | '0' .. '9' =>
               declare
                  Start : constant Positive := I;
               begin
                  if Peek = Character'Pos ('-') then
                     I := I + 1;
                  end if;
                  if Peek not in 48 .. 57 then
                     Bad := True;
                     return;
                  end if;
                  if Peek = 48 then
                     I := I + 1;
                  else
                     while Peek in 48 .. 57 loop
                        I := I + 1;
                     end loop;
                  end if;
                  if Peek = Character'Pos ('.') then
                     I := I + 1;
                     if Peek not in 48 .. 57 then
                        Bad := True;
                        return;
                     end if;
                     while Peek in 48 .. 57 loop
                        I := I + 1;
                     end loop;
                  end if;
                  if Peek in Character'Pos ('e') | Character'Pos ('E') then
                     I := I + 1;
                     if Peek in Character'Pos ('+') | Character'Pos ('-') then
                        I := I + 1;
                     end if;
                     if Peek not in 48 .. 57 then
                        Bad := True;
                        return;
                     end if;
                     while Peek in 48 .. 57 loop
                        I := I + 1;
                     end loop;
                  end if;
                  declare
                     S : String_Id;
                  begin
                     Make_String (H.all, Text_U (Start .. I - 1), S);
                     V := String_To_Number (S);
                  end;
               end;
            when others =>
               Bad := True;
         end case;
      end Parse_Value;
   begin
      Parse_Value (Result, 0);
      White;
      if Bad or else I <= Text_U'Last then
         Throw_Value (Make_Error (Syntax_Error_Proto, "Unexpected token in JSON at position"
                                  & Natural'Image (I - Text_U'First)));
         Result := Undefined_Value;
      end if;
   end JSON_Parse;

   ------------------------------------------------------------------------
   --  Sorting (stable: a merge sort)
   ------------------------------------------------------------------------

   procedure Sort_Values (A : in out Value_Array; Cmp : Value) is
      Tmp : Value_Array (A'Range);

      function Less_Equal (X, Y : Value) return Boolean is
      begin
         if Pending then
            return True;
         end if;
         if X.Kind in Undefined | Empty then
            return Y.Kind in Undefined | Empty;
         elsif Y.Kind in Undefined | Empty then
            return True;
         end if;
         if Cmp.Kind = Object_Value then
            declare
               Rv : Value;
               N  : Value;
            begin
               Call_Value (Cmp, Undefined_Value, [X, Y], Rv);
               if Pending then
                  return True;
               end if;
               To_Number (Rv, N);
               return not (LF (N) > 0.0);
            end;
         end if;
         declare
            SX, SY : String_Id;
         begin
            To_String (X, SX);
            To_String (Y, SY);
            return not Less_String (H.all, SY, SX);
         end;
      end Less_Equal;

      procedure Merge_Sort (Lo, Hi : Integer) is
      begin
         if Hi <= Lo then
            return;
         end if;
         declare
            Mid : constant Integer := (Lo + Hi) / 2;
            I   : Integer := Lo;
            J   : Integer := Mid + 1;
            K   : Integer := Lo;
         begin
            Merge_Sort (Lo, Mid);
            Merge_Sort (Mid + 1, Hi);
            while I <= Mid and then J <= Hi loop
               if Less_Equal (A (I), A (J)) then
                  Tmp (K) := A (I);
                  I := I + 1;
               else
                  Tmp (K) := A (J);
                  J := J + 1;
               end if;
               K := K + 1;
            end loop;
            while I <= Mid loop
               Tmp (K) := A (I);
               I := I + 1;
               K := K + 1;
            end loop;
            while J <= Hi loop
               Tmp (K) := A (J);
               J := J + 1;
               K := K + 1;
            end loop;
            A (Lo .. Hi) := Tmp (Lo .. Hi);
         end;
      end Merge_Sort;
   begin
      Merge_Sort (A'First, A'Last);
   end Sort_Values;

   ------------------------------------------------------------------------
   --  Numbers: toString (radix), toFixed, parseInt
   ------------------------------------------------------------------------

   Digit_Chars : constant String := "0123456789abcdefghijklmnopqrstuvwxyz";

   --  As V8 does it: as few digits after the point as tell X from the
   --  doubles beside it, and zeros for the ones before it past its precision.
   function Radix_String (X : Long_Float; Radix : Positive) return Unit_Array is
      R     : constant Long_Float := Long_Float (Radix);
      A     : constant Long_Float := abs X;
      Int   : Long_Float := Long_Float'Floor (A);
      Frac  : Long_Float := A - Int;
      Half  : Long_Float := (if Frac > 0.0 then Long_Float'Max (To_LF (1), 0.5 * (Long_Float'Succ (A) - A))
                             else 1.0);
      Point : constant := 1_100;           --  digits before it go down from here, those after it up
      Buf   : String (1 .. 2_300);
      First : Natural := Point;
      Last  : Natural := Point;
      D     : Natural;
      M     : Long_Float;
   begin
      Buf (Point) := '.';
      if Frac >= Half then
         loop
            Frac := Frac * R;
            Half := Half * R;
            D := Natural (Long_Float'Floor (Frac));
            Last := Last + 1;
            Buf (Last) := Digit_Chars (D + 1);
            Frac := Frac - Long_Float (D);
            if (Frac > 0.5 or else (Frac = 0.5 and then D mod 2 = 1)) and then Frac + Half > 1.0 then
               --  Up: a last digit that is the highest goes, and the one before it up.
               while Last > Point and then Buf (Last) = Digit_Chars (Radix) loop
                  Last := Last - 1;
               end loop;
               if Last = Point then
                  Int := Int + 1.0;
               else
                  Buf (Last) := (if Buf (Last) = '9' then 'a' else Character'Succ (Buf (Last)));
               end if;
               exit;
            end if;
            exit when Frac < Half;
         end loop;
      end if;
      while Int >= 2.0 ** 53 * R loop
         Int := Int / R;
         First := First - 1;
         Buf (First) := '0';
      end loop;
      loop
         M := Long_Float'Remainder (Int, R);
         if M < 0.0 then
            M := M + R;
         end if;
         First := First - 1;
         Buf (First) := Digit_Chars (Natural (Long_Float'Floor (M)) + 1);
         Int := (Int - M) / R;
         exit when Int <= 0.0;
      end loop;
      return Unit_String ((if X < 0.0 then "-" else "") & Buf (First .. (if Last = Point then Point - 1 else Last)));
   end Radix_String;

   function Fixed (X : Long_Float; Digits_N : Natural) return Unit_Array is
      package Big renames Interpres.Bignum;
      Neg   : constant Boolean := X < 0.0;

      --  |X| times 10 ** Digits_N, to the nearest integer (up from halfway).
      function Scaled return String is
         use type Big.Big;
         A    : constant Long_Float := abs X;
         Near : constant Long_Float := (if Digits_N <= 20 then A * 10.0 ** Digits_N else 1.0E30);
         Frac : constant Long_Float := Near - Long_Float'Floor (Near);
         E    : constant Integer := (if A = 0.0 then 0 else Long_Float'Exponent (A) - 53);
      begin
         if Near < 1.0E12 and then abs (Frac - 0.5) > 0.01 then
            return Big.Image (Big.From_Double (Long_Float'Floor (Near + 0.5)));
         elsif A > 0.0 then
            --  A = M * 2 ** E exactly, M an integer.
            declare
               N    : constant Big.Big := Big.From_Double (Long_Float'Scaling (A, -E))
                 * Big.Power (Big.Make (10), Digits_N);
               Half : constant Big.Big := Big.Shift (Big.Make (1), Long_Long_Integer (Integer'Max (-E - 1, 0)));
            begin
               return Big.Image (if E >= 0 then Big.Shift (N, Long_Long_Integer (E))
                                 else Big.Shift (N + Half, Long_Long_Integer (E)));
            end;
         end if;
         return "0";
      end Scaled;
   begin
      if abs X >= 1.0E21 or else X /= X then
         return Unit_String (Number_Text (To_Bits (X)));
      end if;
      declare
         D      : constant String := Scaled;
         Sign   : constant String := (if Neg then "-" else "");
         Padded : constant String := [1 .. Digits_N + 1 - D'Length => '0'] & D;
         Cut    : constant Natural := Padded'Last - Digits_N;
      begin
         return Unit_String (Sign & Padded (Padded'First .. Cut)
                             & (if Digits_N = 0 then "" else "." & Padded (Cut + 1 .. Padded'Last)));
      end;
   end Fixed;

   function Parse_Int (S : Unit_Array; Radix0 : Long_Long_Integer) return Value is
      I     : Natural := S'First;
      Neg   : Boolean := False;
      Radix : Long_Long_Integer := Radix0;
      R0    : Long_Float := 0.0;
      Any   : Boolean := False;
   begin
      while I <= S'Last and then Is_White (S (I)) loop
         I := I + 1;
      end loop;
      if I <= S'Last and then S (I) in Character'Pos ('+') | Character'Pos ('-') then
         Neg := S (I) = Character'Pos ('-');
         I := I + 1;
      end if;
      if Radix = 0 then
         Radix := 10;
         if I + 1 <= S'Last and then S (I) = 48 and then S (I + 1) in Character'Pos ('x') | Character'Pos ('X') then
            Radix := 16;
            I := I + 2;
         end if;
      elsif Radix = 16 then
         if I + 1 <= S'Last and then S (I) = 48 and then S (I + 1) in Character'Pos ('x') | Character'Pos ('X') then
            I := I + 2;
         end if;
      end if;
      if Radix < 2 or else Radix > 36 then
         return NaN_Value;
      end if;
      while I <= S'Last loop
         declare
            C : constant Code_Unit := S (I);
            D : Long_Long_Integer;
         begin
            if C in 48 .. 57 then
               D := Long_Long_Integer (C - 48);
            elsif C in 97 .. 122 then
               D := Long_Long_Integer (C - 87);
            elsif C in 65 .. 90 then
               D := Long_Long_Integer (C - 55);
            else
               exit;
            end if;
            exit when D >= Radix;
            R0 := R0 * Long_Float (Radix) + Long_Float (D);
            Any := True;
         end;
         I := I + 1;
      end loop;
      if not Any then
         return NaN_Value;
      end if;
      if Radix = 10 and then R0 >= 2.0**53 then
         --  Exactly, as a decimal literal.
         declare
            J : constant Natural := I - 1;
            K : Natural := J;
         begin
            while K >= S'First and then S (K) in 48 .. 57 loop
               K := K - 1;
            end loop;
            declare
               Sid_V : String_Id;
            begin
               Make_String (H.all, S (K + 1 .. J), Sid_V);
               declare
                  V : constant Value := String_To_Number (Sid_V);
               begin
                  return (if Neg then Num (-LF (V)) else V);
               end;
            end;
         end;
      end if;
      return Num ((if Neg then -R0 else R0));
   end Parse_Int;

   function Parse_Float (S : Unit_Array) return Value is
      I : Natural := S'First;
      J : Natural;
   begin
      while I <= S'Last and then Is_White (S (I)) loop
         I := I + 1;
      end loop;
      J := I;
      if J <= S'Last and then S (J) in Character'Pos ('+') | Character'Pos ('-') then
         J := J + 1;
      end if;
      if J + 7 <= S'Last and then S (J .. J + 7) = Unit_String ("Infinity") then
         return Num ((if S (I) = Character'Pos ('-') then -1.0 else 1.0) * To_LF (Interpres.Doubles.Infinity));
      end if;
      declare
         Digits_Seen : Boolean := False;
         Last_Good   : Natural := 0;
      begin
         while J <= S'Last and then S (J) in 48 .. 57 loop
            J := J + 1;
            Digits_Seen := True;
         end loop;
         if Digits_Seen then
            Last_Good := J - 1;
         end if;
         if J <= S'Last and then S (J) = Character'Pos ('.') then
            J := J + 1;
            while J <= S'Last and then S (J) in 48 .. 57 loop
               J := J + 1;
               Digits_Seen := True;
               Last_Good := J - 1;
            end loop;
         end if;
         if not Digits_Seen then
            return NaN_Value;
         end if;
         if J <= S'Last and then S (J) in Character'Pos ('e') | Character'Pos ('E') then
            declare
               K : Natural := J + 1;
            begin
               if K <= S'Last and then S (K) in Character'Pos ('+') | Character'Pos ('-') then
                  K := K + 1;
               end if;
               if K <= S'Last and then S (K) in 48 .. 57 then
                  while K <= S'Last and then S (K) in 48 .. 57 loop
                     K := K + 1;
                  end loop;
                  Last_Good := K - 1;
               end if;
            end;
         end if;
         declare
            T : constant Unit_Array := S (I .. Last_Good);
            Sid_V : String_Id;
         begin
            --  "5." and ".5" read as numbers; a trailing dot is dropped.
            if T (T'Last) = Character'Pos ('.') then
               Make_String (H.all, T (T'First .. T'Last - 1), Sid_V);
            else
               Make_String (H.all, T, Sid_V);
            end if;
            return String_To_Number (Sid_V);
         end;
      end;
   end Parse_Float;

   Seed : Unsigned_64 := 16#2545_F491_4F6C_DD1D#;

   function Random return Long_Float is
   begin
      Seed := Seed xor Shift_Left (Seed, 13);
      Seed := Seed xor Shift_Right (Seed, 7);
      Seed := Seed xor Shift_Left (Seed, 17);
      return Long_Float (Shift_Right (Seed, 11)) / 2.0**53;
   end Random;

   function Math_1 (F : Native_Id; X : Long_Float) return Long_Float is
      Inf : constant Long_Float := To_LF (Interpres.Doubles.Infinity);
   begin
      if X /= X then
         return X;
      end if;
      case F is
         when N_Math_Abs => return abs X;
         when N_Math_Floor => return (if abs X = Inf then X else Long_Float'Floor (X));
         when N_Math_Ceil =>
            return (if abs X = Inf then X
                    elsif X < 0.0 and then X > -1.0 then -0.0 else Long_Float'Ceiling (X));
         when N_Math_Round =>
            if abs X = Inf or else X = Long_Float'Floor (X) then
               return X;
            elsif X < 0.0 and then X >= -0.5 then
               return -0.0;
            else
               return Long_Float'Floor (X + 0.5);
            end if;
         when N_Math_Trunc => return (if abs X = Inf then X else Long_Float'Truncation (X));
         when N_Math_Sign => return (if X > 0.0 then 1.0 elsif X < 0.0 then -1.0 else X);
         when N_Math_Sqrt => return (if X < 0.0 then To_LF (Interpres.Doubles.NaN) elsif X = Inf then X else Sqrt (X));
         when N_Math_Cbrt =>
            return (if X = 0.0 or else abs X = Inf then X
                    elsif X < 0.0 then -(Exp (Log (-X) / 3.0)) else Exp (Log (X) / 3.0));
         when N_Math_Sin => return (if abs X = Inf then To_LF (Interpres.Doubles.NaN) else Sin (X));
         when N_Math_Cos => return (if abs X = Inf then To_LF (Interpres.Doubles.NaN) else Cos (X));
         when N_Math_Tan => return (if abs X = Inf then To_LF (Interpres.Doubles.NaN) else Tan (X));
         when N_Math_Asin => return (if abs X > 1.0 then To_LF (Interpres.Doubles.NaN) else Arcsin (X));
         when N_Math_Acos => return (if abs X > 1.0 then To_LF (Interpres.Doubles.NaN) else Arccos (X));
         when N_Math_Atan =>
            return (if X = Inf then Ada.Numerics.Pi / 2.0 elsif X = -Inf then -Ada.Numerics.Pi / 2.0 else Arctan (X));
         when N_Math_Exp =>
            return (if X = -Inf then 0.0 elsif X > 709.8 then Inf elsif X < -745.2 then 0.0 else Exp (X));
         when N_Math_Expm1 =>
            return (if X = -Inf then -1.0 elsif X > 709.8 then Inf
                    elsif abs X < 1.0E-5 then X + X * X / 2.0 + X * X * X / 6.0 else Exp (X) - 1.0);
         when N_Math_Log | N_Math_Log2 | N_Math_Log10 | N_Math_Log1p =>
            declare
               Y : constant Long_Float := (if F = N_Math_Log1p then X + 1.0 else X);
            begin
               if Y < 0.0 then
                  return To_LF (Interpres.Doubles.NaN);
               elsif Y = 0.0 then
                  return -Inf;
               elsif Y = Inf then
                  return Inf;
               end if;
               case F is
                  when N_Math_Log2 =>
                     declare
                        L : constant Long_Float := Log (Y) / Log (2.0);
                        R2 : constant Long_Float := Long_Float'Rounding (L);
                     begin
                        return (if abs (L - R2) < 1.0E-13 and then 2.0 ** Integer (R2) = Y then R2 else L);
                     end;
                  when N_Math_Log10 =>
                     declare
                        L : constant Long_Float := Log (Y, 10.0);
                        R2 : constant Long_Float := Long_Float'Rounding (L);
                     begin
                        return (if abs (L - R2) < 1.0E-13 and then abs R2 < 300.0 and then 10.0 ** Integer (R2) = Y
                                then R2 else L);
                     end;
                  when N_Math_Log1p =>
                     return (if abs X < 1.0E-5 then X - X * X / 2.0 + X * X * X / 3.0 else Log (Y));
                  when others =>
                     return Log (Y);
               end case;
            end;
         when N_Math_Sinh =>
            return (if abs X = Inf or else X = 0.0 then X elsif abs X > 710.0 then (if X > 0.0 then Inf else -Inf)
                    else Sinh (X));
         when N_Math_Cosh => return (if abs X = Inf then Inf elsif abs X > 710.0 then Inf else Cosh (X));
         when N_Math_Tanh =>
            return (if X = Inf then 1.0 elsif X = -Inf then -1.0 elsif abs X > 20.0 then (if X > 0.0 then 1.0 else -1.0)
                    else Tanh (X));
         when N_Math_Fround =>
            declare
               F32 : constant Float := Float (X);
            begin
               return Long_Float (F32);
            end;
         when others => return X;
      end case;
   end Math_1;

   function Case_Map (S : String_Id; Upper : Boolean) return Unit_Array is
      U : Unit_Array := Units (S);
   begin
      for C of U loop
         if C < 128 then
            if Upper and then C in 97 .. 122 then
               C := C - 32;
            elsif not Upper and then C in 65 .. 90 then
               C := C + 32;
            end if;
         elsif C not in 16#D800# .. 16#DFFF# then
            declare
               W : constant Wide_Character := Wide_Character'Val (Natural (C));
               M : constant Wide_Character :=
                 (if Upper then Ada.Wide_Characters.Handling.To_Upper (W)
                  else Ada.Wide_Characters.Handling.To_Lower (W));
            begin
               C := Code_Unit (Wide_Character'Pos (M));
            end;
         end if;
      end loop;
      return U;
   end Case_Map;

   --  The prototype a native constructor gives: new.target's, when a
   --  class extends it.
   function Proto_For (Default : Object_Id) return Object_Id is
      P : Value;
   begin
      if Construct and then Native_New_Target.Kind = Object_Value then
         Get (Native_New_Target, A_Prototype, P);
         if P.Kind = Object_Value then
            return Oid (P);
         end if;
      end if;
      return Default;
   end Proto_For;

   procedure Make_Native_Error (Proto : Object_Id) is
      O : Object_Id;
   begin
      New_Object (H.all, Error_Object, Proto_For (Proto), O);
      if Argc >= 1 and then Arg (1).Kind not in Undefined | Empty then
         Put (O, A_Message, Str (Arg_String (1)), Enumerable => False);
      end if;
      Put (O, Atom_Of ("stack"), New_Units (Error_Label (O) & Unit_String (ASCII.LF & "    at <anonymous>")),
           Enumerable => False);
      R := Obj (O);
   end Make_Native_Error;

   --  InstallErrorCause (20.5.8.1): options.cause, when it has one.
   procedure Install_Cause (Options : Value) is
      C : Value;
   begin
      if Options.Kind = Object_Value and then R.Kind = Object_Value then
         if Has_Property (Oid (Options), Atom_Of ("cause")) then
            Get (Options, Atom_Of ("cause"), C);
            Put (Oid (R), Atom_Of ("cause"), C, Enumerable => False);
         end if;
      end if;
   end Install_Cause;

   --  encodeURI and encodeURIComponent (19.2.6.5): UTF-8, percent-escaped.
   procedure Encode_URI (Keep_Reserved : Boolean) is
      S   : constant Unit_Array := Units (Arg_String (1));
      Hex : constant String := "0123456789ABCDEF";
      Buf : Unit_Array (1 .. 12 * S'Length + 1);
      N   : Natural := 0;
      K   : Natural := S'First;

      function Unreserved (C : Code_Unit) return Boolean is
        (C in 65 .. 90 | 97 .. 122 | 48 .. 57
         or else Character'Val (C) in '-' | '_' | '.' | '!' | '~' | '*' | ''' | '(' | ')'
         or else (Keep_Reserved and then Character'Val (C) in ';' | '/' | '?' | ':' | '@' | '&' | '=' | '+' | '$'
                  | ',' | '#'));

      procedure Byte (B : Natural) is
      begin
         Buf (N + 1) := Character'Pos ('%');
         Buf (N + 2) := Character'Pos (Hex (B / 16 + 1));
         Buf (N + 3) := Character'Pos (Hex (B mod 16 + 1));
         N := N + 3;
      end Byte;
   begin
      while K <= S'Last loop
         declare
            C  : constant Code_Unit := S (K);
            CP : Natural;
         begin
            if C < 128 and then Unreserved (C) then
               N := N + 1;
               Buf (N) := C;
               K := K + 1;
            else
               if C in 16#DC00# .. 16#DFFF# then
                  Throw_Value (Make_Error (URI_Error_Proto, "URI malformed"));
                  return;
               elsif C in 16#D800# .. 16#DBFF# then
                  if K = S'Last or else S (K + 1) not in 16#DC00# .. 16#DFFF# then
                     Throw_Value (Make_Error (URI_Error_Proto, "URI malformed"));
                     return;
                  end if;
                  CP := 16#10000# + (Natural (C) - 16#D800#) * 1024 + (Natural (S (K + 1)) - 16#DC00#);
                  K := K + 2;
               else
                  CP := Natural (C);
                  K := K + 1;
               end if;
               if CP < 16#80# then
                  Byte (CP);
               elsif CP < 16#800# then
                  Byte (16#C0# + CP / 64);
                  Byte (16#80# + CP mod 64);
               elsif CP < 16#10000# then
                  Byte (16#E0# + CP / 4096);
                  Byte (16#80# + CP / 64 mod 64);
                  Byte (16#80# + CP mod 64);
               else
                  Byte (16#F0# + CP / 262144);
                  Byte (16#80# + CP / 4096 mod 64);
                  Byte (16#80# + CP / 64 mod 64);
                  Byte (16#80# + CP mod 64);
               end if;
            end if;
         end;
      end loop;
      R := New_Units (Buf (1 .. N));
   end Encode_URI;

   --  decodeURI and decodeURIComponent (19.2.6.1): percent-escaped UTF-8;
   --  decodeURI leaves an escaped reserved character escaped.
   procedure Decode_URI (Keep_Reserved : Boolean) is
      S   : constant Unit_Array := Units (Arg_String (1));
      Buf : Unit_Array (1 .. S'Length + 1);
      N   : Natural := 0;
      K   : Natural := S'First;

      function Hex (C : Code_Unit) return Integer is
        (if C in 48 .. 57 then Integer (C) - 48 elsif C in 65 .. 70 then Integer (C) - 55
         elsif C in 97 .. 102 then Integer (C) - 87 else -1);

      --  The byte escaped at J, or -1.
      function Byte_At (J : Natural) return Integer is
        (if J + 2 <= S'Last and then S (J) = Character'Pos ('%') and then Hex (S (J + 1)) >= 0
           and then Hex (S (J + 2)) >= 0
         then Hex (S (J + 1)) * 16 + Hex (S (J + 2)) else -1);

      procedure Malformed is
      begin
         Throw_Value (Make_Error (URI_Error_Proto, "URI malformed"));
      end Malformed;
   begin
      while K <= S'Last loop
         if S (K) /= Character'Pos ('%') then
            N := N + 1;
            Buf (N) := S (K);
            K := K + 1;
         else
            declare
               B : constant Integer := Byte_At (K);
            begin
               if B < 0 then
                  Malformed;
                  return;
               end if;
               if B < 128 then
                  if Keep_Reserved and then Character'Val (B) in ';' | '/' | '?' | ':' | '@' | '&' | '=' | '+' | '$'
                    | ',' | '#'
                  then
                     Buf (N + 1 .. N + 3) := S (K .. K + 2);
                     N := N + 3;
                  else
                     N := N + 1;
                     Buf (N) := Code_Unit (B);
                  end if;
                  K := K + 3;
               else
                  declare
                     Count : constant Natural :=
                       (if B in 16#C2# .. 16#DF# then 2 elsif B in 16#E0# .. 16#EF# then 3
                        elsif B in 16#F0# .. 16#F4# then 4 else 0);
                     CP    : Natural;
                  begin
                     if Count = 0 then
                        Malformed;
                        return;
                     end if;
                     CP := (if Count = 2 then B - 16#C0# elsif Count = 3 then B - 16#E0# else B - 16#F0#);
                     for J in 1 .. Count - 1 loop
                        declare
                           X : constant Integer := Byte_At (K + 3 * J);
                        begin
                           if X not in 16#80# .. 16#BF# then
                              Malformed;
                              return;
                           end if;
                           CP := CP * 64 + (X - 16#80#);
                        end;
                     end loop;
                     if (Count = 3 and then (CP < 16#800# or else CP in 16#D800# .. 16#DFFF#))
                       or else (Count = 4 and then CP not in 16#10000# .. 16#10FFFF#)
                     then
                        Malformed;
                        return;
                     end if;
                     if CP >= 16#10000# then
                        Buf (N + 1) := Code_Unit (16#D800# + (CP - 16#10000#) / 1024);
                        Buf (N + 2) := Code_Unit (16#DC00# + (CP - 16#10000#) mod 1024);
                        N := N + 2;
                     else
                        N := N + 1;
                        Buf (N) := Code_Unit (CP);
                     end if;
                     K := K + 3 * Count;
                  end;
               end if;
            end;
         end if;
      end loop;
      R := New_Units (Buf (1 .. N));
   end Decode_URI;

   --  An array made from a Value_Array.
   function Array_Of (Vs : Value_Array) return Value is
      A : Object_Id;
   begin
      New_Array (Vs'Length, A);
      for K in Vs'Range loop
         H.Slots (H.Objects (A).Elements + K - Vs'First) := Vs (K);
      end loop;
      return Obj (A);
   end Array_Of;

   function Values_Of (O : Object_Id) return Value_Array is
      L : constant Natural := Length_Of (O);
      V : Value_Array (1 .. L);
   begin
      for K in 0 .. L - 1 loop
         V (K + 1) := Get_Index (O, K);
      end loop;
      return V;
   end Values_Of;

   procedure Iterate_Callback (O : Object_Id; F : Value; Kind : Native_Id) is
      L     : constant Natural := Length_Of (O);
      Out_A : Object_Id := 0;
   begin
      R := Undefined_Value;
      if not Need_Callable (F) then
         return;
      end if;
      if Kind in N_Array_Map | N_Array_Filter then
         if Kind = N_Array_Map and then L = Longest and then Full_Length > 2.0 ** 32 - 1.0 then
            Throw_Range ("Invalid array length");
            return;
         end if;
         New_Array ((if Kind = N_Array_Map then L else 0), Out_A);
         if Fatal then
            return;
         end if;
         if Kind = N_Array_Map then
            for K in 0 .. L - 1 loop
               H.Slots (H.Objects (Out_A).Elements + K) := Empty_Value;
            end loop;
         end if;
         R := Obj (Out_A);
      end if;
      case Kind is
         when N_Array_Every => R := True_Value;
         when N_Array_Some => R := False_Value;
         when N_Array_Find_Index | N_Array_Find_Last_Index => R := Int_Value (-1);
         when others => null;
      end case;
      for J in 0 .. L - 1 loop
         declare
            K  : constant Natural := (if Kind in N_Array_Find_Last | N_Array_Find_Last_Index then L - 1 - J else J);
            Fv : Value;
            E  : Value;
         begin
            if Kind in N_Array_Find | N_Array_Find_Index | N_Array_Find_Last | N_Array_Find_Last_Index
              or else Has_Index (O, K)
            then
               E := Get_Index (O, K);
               Call_Value (F, Arg (2), [E, Index_Value (K), Obj (O)], Fv);
               exit when Pending;
               case Kind is
                  when N_Array_Map =>
                     H.Slots (H.Objects (Out_A).Elements + K) := Fv;
                  when N_Array_Filter =>
                     if To_Boolean (Fv) then
                        Push (Out_A, E);
                     end if;
                  when N_Array_Some =>
                     if To_Boolean (Fv) then
                        R := True_Value;
                        exit;
                     end if;
                  when N_Array_Every =>
                     if not To_Boolean (Fv) then
                        R := False_Value;
                        exit;
                     end if;
                  when N_Array_Find | N_Array_Find_Last =>
                     if To_Boolean (Fv) then
                        R := E;
                        exit;
                     end if;
                  when N_Array_Find_Index | N_Array_Find_Last_Index =>
                     if To_Boolean (Fv) then
                        R := Index_Value (K);
                        exit;
                     end if;
                  when others =>
                     null;
               end case;
            end if;
         end;
      end loop;
   end Iterate_Callback;

   procedure Flatten (Target : Object_Id; Src : Object_Id; Depth : Long_Long_Integer) is
   begin
      if Stack_Spent then
         Too_Deep;
         return;
      end if;
      for K in 0 .. Length_Of (Src) - 1 loop
         exit when Pending;
         if Has_Index (Src, K) then
            declare
               E : constant Value := Get_Index (Src, K);
            begin
               if Depth > 0 and then E.Kind = Object_Value and then H.Objects (Oid (E)).Class = Array_Object then
                  Flatten (Target, Oid (E), Depth - 1);
               else
                  Push (Target, E);
               end if;
            end;
         end if;
      end loop;
   end Flatten;

   function Str_Slice (S : String_Id; From, To : Natural) return Value is
      Sub : String_Id;
   begin
      if To <= From then
         return Str (A_Empty);
      end if;
      Substring (H.all, S, From + 1, To, Sub);   --  (1-based, inclusive)
      return Str (Sub);
   end Str_Slice;

   procedure Make_Iterator_Of (O : Object_Id; Kind : Natural) is
      It : Object_Id;
   begin
      New_Object (H.all, Iterator_Object, Iterator_Proto, It);
      H.Objects (It).This_Value := Obj (O);
      H.Objects (It).Home := Kind;
      R := Obj (It);
   end Make_Iterator_Of;

   function Time_Ms return Long_Float is
      use Ada.Calendar;
      Now : constant Time := Clock;
   begin
      return Long_Float'Floor (Long_Float (Now - Time_Of (1970, 1, 1, 0.0)) * 1000.0);
   end Time_Ms;

begin
   R := Undefined_Value;
   if Id in N_Str_Replace | N_Str_Replace_All | N_Str_Split
     and then Argc >= 1 and then Stack (First).Kind = Object_Value
     and then H.Objects (Oid (Stack (First))).Class = RegExp_Object
   then
      Regexp_Native (Id, This, First, Argc, Construct, R);
      return;
   end if;
   if Id in N_Array_Push | N_Array_Pop | N_Array_Shift | N_Array_Unshift | N_Array_Splice | N_Array_Reverse
          | N_Array_Sort | N_Array_Fill
     and then This.Kind = Object_Value and then H.Objects (Oid (This)).Class = Array_Object
     and then (H.Objects (Oid (This)).Frozen
               or else (not H.Objects (Oid (This)).Extensible and then Id in N_Array_Push | N_Array_Unshift))
   then
      if Id in N_Array_Push | N_Array_Unshift then
         Throw_Type ("Cannot add property" & Natural'Image (H.Objects (Oid (This)).Length)
                     & ", object is not extensible");
      else
         Throw_Type ("Cannot assign to read only property '0' of object '[object Array]'");
      end if;
      return;
   end if;
   case Id is
      when N_None =>
         null;
      when N_Console_Log =>
         Console_Log;

      ----------------------------------------------------------------- Object
      when N_Object =>
         if Arg (1).Kind = Object_Value then
            R := Arg (1);
         elsif Arg (1).Kind not in Undefined | Null_Kind | Empty then
            R := Boxed (Arg (1));
         else
            declare
               O : Object_Id;
            begin
               New_Object (H.all, Ordinary, Object_Proto, O);
               R := Obj (O);
            end;
         end if;
      when N_Object_Keys | N_Object_Values | N_Object_Entries | N_Object_Get_Own_Names =>
         if Arg (1).Kind in Undefined | Null_Kind then
            Throw_Type ("Cannot convert undefined or null to object");
            return;
         end if;
         declare
            Keys : Object_Id;
         begin
            New_Array (0, Keys);
            if Arg (1).Kind = Object_Value then
               Own_Keys (Oid (Arg (1)), Keys, Enumerable_Only => Id /= N_Object_Get_Own_Names,
                         With_Length => Id = N_Object_Get_Own_Names
                                        and then H.Objects (Oid (Arg (1))).Class = Array_Object);
            elsif Arg (1).Kind = String_Value then
               For_In_Keys (Arg (1), Keys);
            end if;
            if Id in N_Object_Keys | N_Object_Get_Own_Names then
               R := Obj (Keys);
            else
               declare
                  Out_A : Object_Id;
               begin
                  New_Array (0, Out_A);
                  for K in 0 .. H.Objects (Keys).Length - 1 loop
                     declare
                        Key : constant Value := Element (H.all, Keys, K);
                        V   : Value;
                        A   : Atom;
                     begin
                        Intern (H.all, Sid (Key), A);
                        Get (Arg (1), A, V);
                        exit when Pending;
                        if Id = N_Object_Values then
                           Push (Out_A, V);
                        else
                           Push (Out_A, Array_Of ([Key, V]));
                        end if;
                     end;
                  end loop;
                  R := Obj (Out_A);
               end;
            end if;
         end;
      when N_Object_Assign =>
         if Arg (1).Kind /= Object_Value then
            Throw_Type ("Cannot convert undefined or null to object");
            return;
         end if;
         for J in 2 .. Argc loop
            if Arg (J).Kind = Object_Value then
               declare
                  Keys : Object_Id;
               begin
                  New_Array (0, Keys);
                  Own_Keys (Oid (Arg (J)), Keys);
                  for K in 0 .. H.Objects (Keys).Length - 1 loop
                     declare
                        A : Atom;
                        V : Value;
                     begin
                        Intern (H.all, Sid (Element (H.all, Keys, K)), A);
                        Get (Arg (J), A, V);
                        exit when Pending;
                        Set (Arg (1), A, V, True);
                     end;
                  end loop;
               end;
            end if;
         end loop;
         R := Arg (1);
      when N_Object_Create =>
         if Arg (1).Kind not in Object_Value | Null_Kind then
            Throw_Type ("Object prototype may only be an Object or null");
            return;
         end if;
         declare
            O : Object_Id;
         begin
            New_Object (H.all, Ordinary, (if Arg (1).Kind = Object_Value then Oid (Arg (1)) else 0), O);
            R := Obj (O);
         end;
      when N_Object_Get_Proto =>
         declare
            V : constant Value := Arg (1);
            P : Object_Id := 0;
         begin
            case V.Kind is
               when Object_Value => P := H.Objects (Oid (V)).Proto;
               when String_Value => P := String_Proto;
               when Number_Value => P := Number_Proto;
               when Boolean_Value => P := Boolean_Proto;
               when others =>
                  Throw_Type ("Cannot convert undefined or null to object");
                  return;
            end case;
            R := (if P = 0 then Null_Value else Obj (P));
         end;
      when N_Proto_Get_Proto =>
         --  Object.prototype.__proto__'s getter.
         case This.Kind is
            when Object_Value =>
               R := (if H.Objects (Oid (This)).Proto = 0 then Null_Value else Obj (H.Objects (Oid (This)).Proto));
            when String_Value => R := Obj (String_Proto);
            when Number_Value => R := Obj (Number_Proto);
            when Boolean_Value => R := Obj (Boolean_Proto);
            when Symbol_Value => R := Obj (Symbol_Proto);
            when BigInt_Value => R := Obj (BigInt_Proto);
            when others =>
               Throw_Type ("Cannot convert undefined or null to object");
         end case;
      when N_Object_Set_Proto | N_Proto_Set_Proto =>
         declare
            Target : constant Value := (if Id = N_Proto_Set_Proto then This else Arg (1));
            P      : constant Value := (if Id = N_Proto_Set_Proto then Arg (1) else Arg (2));
         begin
            R := (if Id = N_Proto_Set_Proto then Undefined_Value else Target);
            if Target.Kind in Undefined | Null_Kind then
               Throw_Type ((if Id = N_Proto_Set_Proto then "Object.prototype.__proto__ called on null or undefined"
                            else "Object.setPrototypeOf called on null or undefined"));
               return;
            end if;
            if P.Kind not in Object_Value | Null_Kind then
               if Id = N_Object_Set_Proto then
                  declare
                     T : String_Id;
                  begin
                     if P.Kind = Symbol_Value then
                        Throw_Type ("Object prototype may only be an Object or null: Symbol()");
                     else
                        To_String (P, T);
                        Throw_Type ("Object prototype may only be an Object or null: " & To_UTF8 (H.all, T));
                     end if;
                  end;
               end if;
               return;
            end if;
            if Target.Kind /= Object_Value then
               return;
            end if;
            declare
               O   : constant Object_Id := Oid (Target);
               New_P : constant Object_Id := (if P.Kind = Object_Value then Oid (P) else 0);
               Walk  : Object_Id := New_P;
            begin
               if H.Objects (O).Proto = New_P then
                  return;
               end if;
               if not H.Objects (O).Extensible then
                  Throw_Type (Object_Label (O) & " is not extensible");
                  return;
               end if;
               while Walk /= 0 loop
                  if Walk = O then
                     Throw_Type ("Cyclic __proto__ value");
                     return;
                  end if;
                  Walk := H.Objects (Walk).Proto;
               end loop;
               Set_Proto (H.all, O, New_P);
            end;
         end;
      when N_Object_Define_Property | N_Reflect_Define_Property =>
         if Arg (1).Kind /= Object_Value then
            Throw_Type ((if Id = N_Object_Define_Property then "Object.defineProperty called on non-object"
                         else "Reflect.defineProperty called on non-object"));
            return;
         end if;
         if Arg (3).Kind /= Object_Value then
            Throw_Type ("Property description must be an object: " & Atom_Text (Type_Name (Arg (3))));
            return;
         end if;
         declare
            Key : Atom;
            Ok  : Boolean;
         begin
            To_Key (Arg (2), Key);
            if Pending then
               return;
            end if;
            Define_Own (Oid (Arg (1)), Key, Arg (3), Ok, Throw => Id = N_Object_Define_Property);
            R := (if Id = N_Object_Define_Property then Arg (1) else Bool (Ok));
         end;
      when N_Object_Define_Properties =>
         if Arg (1).Kind /= Object_Value then
            Throw_Type ("Object.defineProperties called on non-object");
            return;
         end if;
         Define_All (Oid (Arg (1)), Arg (2));
         R := Arg (1);
      when N_Object_Get_Own_Descriptor | N_Reflect_Get_Own_Descriptor =>
         if Arg (1).Kind in Undefined | Null_Kind
           or else (Id = N_Reflect_Get_Own_Descriptor and then Arg (1).Kind /= Object_Value)
         then
            Throw_Type ((if Id = N_Reflect_Get_Own_Descriptor
                         then "Reflect.getOwnPropertyDescriptor called on non-object"
                         else "Cannot convert undefined or null to object"));
            return;
         end if;
         declare
            Key : Atom;
         begin
            To_Key (Arg (2), Key);
            if not Pending then
               Descriptor (Arg (1), Key, R);
            end if;
         end;
      when N_Object_Get_Own_Descriptors =>
         declare
            Keys : Object_Id;
            O    : Object_Id;
            D    : Value;
            K    : Atom;
         begin
            New_Object (H.all, Ordinary, Object_Proto, O);
            R := Obj (O);
            if Arg (1).Kind /= Object_Value then
               return;
            end if;
            All_Own_Keys (Oid (Arg (1)), Keys);
            for J in 0 .. H.Objects (Keys).Length - 1 loop
               To_Key (Element (H.all, Keys, J), K);
               Descriptor (Arg (1), K, D);
               Put (O, K, D);
            end loop;
         end;
      when N_Object_Freeze | N_Object_Seal | N_Object_Prevent_Extensions | N_Reflect_Prevent_Extensions =>
         if Arg (1).Kind = Object_Value then
            declare
               O : constant Object_Id := Oid (Arg (1));
            begin
               H.Objects (O).Extensible := False;
               if Id = N_Object_Freeze then
                  --  Function specials first, so they are frozen too.
                  if Is_Callable (Arg (1)) then
                     declare
                        Ignored : Value;
                     begin
                        Get (Arg (1), A_Prototype, Ignored);
                     end;
                  end if;
                  Lock (H.all, O, Freeze => True);
                  H.Objects (O).Frozen := True;
                  H.Objects (O).Sealed := True;
               elsif Id = N_Object_Seal then
                  Lock (H.all, O, Freeze => False);
                  H.Objects (O).Sealed := True;
               end if;
            end;
         elsif Id = N_Reflect_Prevent_Extensions then
            Throw_Type ("Reflect.preventExtensions called on non-object");
            return;
         end if;
         R := (if Id = N_Reflect_Prevent_Extensions then True_Value else Arg (1));
      when N_Object_Is_Frozen | N_Object_Is_Sealed =>
         if Arg (1).Kind /= Object_Value then
            R := True_Value;
            return;
         end if;
         declare
            O : constant Object_Id := Oid (Arg (1));
            S : Shape_Id := H.Objects (O).Shape;
            Locked : Boolean := not H.Objects (O).Extensible;
         begin
            if Locked and then H.Objects (O).Class in Array_Object | Arguments_Object
              and then H.Objects (O).Length > 0
              and then not (if Id = N_Object_Is_Frozen then H.Objects (O).Frozen
                            else H.Objects (O).Frozen or else H.Objects (O).Sealed)
            then
               Locked := False;
            end if;
            while Locked and then S /= 0 and then H.Shapes (S).Key /= 0 loop
               if H.Slots (H.Objects (O).Slots + H.Shapes (S).Slot).Kind /= Empty
                 and then (H.Shapes (S).Configurable
                           or else (Id = N_Object_Is_Frozen and then not H.Shapes (S).Accessor
                                    and then H.Shapes (S).Writable))
               then
                  Locked := False;
               end if;
               S := H.Shapes (S).Parent;
            end loop;
            R := Bool (Locked);
         end;
      when N_Object_Is_Extensible | N_Reflect_Is_Extensible =>
         if Arg (1).Kind /= Object_Value and then Id = N_Reflect_Is_Extensible then
            Throw_Type ("Reflect.isExtensible called on non-object");
            return;
         end if;
         R := Bool (Arg (1).Kind = Object_Value and then H.Objects (Oid (Arg (1))).Extensible);

      ----------------------------------------------------------------- Reflect
      when N_Reflect_Apply | N_Reflect_Construct =>
         if not Is_Callable (Arg (1)) then
            Throw_Type (Atom_Text (Type_Name (Arg (1))) & " is not a function");
            return;
         end if;
         declare
            L : constant Value := (if Id = N_Reflect_Apply then Arg (3) else Arg (2));
            N : Natural := 0;
         begin
            if L.Kind /= Object_Value then
               Throw_Type ("CreateListFromArrayLike called on non-object");
               return;
            end if;
            declare
               LV : Value;
            begin
               Get (L, A_Length, LV);
               N := Natural (Long_Long_Integer'Max (0, Long_Long_Integer'Min (To_Integer (LF (LV)), 100_000)));
            end;
            declare
               Args : Value_Array (1 .. N);
            begin
               for K in 1 .. N loop
                  Get (L, Index_Atom (K - 1), Args (K));
               end loop;
               if Pending then
                  return;
               end if;
               if Id = N_Reflect_Apply then
                  Call_Value (Arg (1), Arg (2), Args, R);
               else
                  Construct_Value (Arg (1), Args, (if Argc >= 3 then Arg (3) else Arg (1)), R);
               end if;
            end;
         end;
      when N_Reflect_Delete_Property | N_Reflect_Get | N_Reflect_Has | N_Reflect_Own_Keys | N_Reflect_Set
         | N_Reflect_Get_Proto | N_Reflect_Set_Proto =>
         if Arg (1).Kind /= Object_Value then
            Throw_Type ("Reflect method called on non-object");
            return;
         end if;
         declare
            O   : constant Object_Id := Oid (Arg (1));
            Key : Atom := A_Empty;
         begin
            if Id in N_Reflect_Delete_Property | N_Reflect_Get | N_Reflect_Has | N_Reflect_Set then
               To_Key (Arg (2), Key);
               if Pending then
                  return;
               end if;
            end if;
            case Id is
               when N_Reflect_Get =>
                  Get_From (O, Key, (if Argc >= 3 then Arg (3) else Arg (1)), R);
               when N_Reflect_Set =>
                  declare
                     Ok : Boolean;
                  begin
                     Try_Set (Arg (1), Key, Arg (3), False, Ok);
                     R := Bool (Ok);
                  end;
               when N_Reflect_Has =>
                  R := Bool (Has_Property (O, Key));
               when N_Reflect_Own_Keys =>
                  declare
                     Keys : Object_Id;
                  begin
                     All_Own_Keys (O, Keys);
                     R := Obj (Keys);
                  end;
               when N_Reflect_Get_Proto =>
                  R := (if H.Objects (O).Proto = 0 then Null_Value else Obj (H.Objects (O).Proto));
               when N_Reflect_Set_Proto =>
                  if Arg (2).Kind not in Object_Value | Null_Kind then
                     Throw_Type ("Object prototype may only be an Object or null");
                     return;
                  end if;
                  if not H.Objects (O).Extensible then
                     R := False_Value;
                     return;
                  end if;
                  Set_Proto (H.all, O, (if Arg (2).Kind = Null_Kind then 0 else Oid (Arg (2))));
                  R := True_Value;
               when others =>   --  deleteProperty
                  declare
                     Ok : Boolean;
                  begin
                     Delete_Property (O, Key, Ok);
                     R := Bool (Ok);
                  end;
            end case;
         end;

      ----------------------------------------------------------------- well-formed strings
      when N_Str_Is_Well_Formed | N_Str_To_Well_Formed =>
         if This.Kind in Undefined | Null_Kind then
            Throw_Type ("String.prototype method called on null or undefined");
            return;
         end if;
         declare
            S  : String_Id;
         begin
            To_String (This, S);
            declare
               U    : Unit_Array := Units (S);
               Good : Boolean := True;
               K    : Natural := U'First;
            begin
               while K <= U'Last loop
                  if U (K) in 16#D800# .. 16#DBFF# and then K < U'Last and then U (K + 1) in 16#DC00# .. 16#DFFF#
                  then
                     K := K + 2;
                  else
                     if U (K) in 16#D800# .. 16#DFFF# then
                        Good := False;
                        U (K) := 16#FFFD#;
                     end if;
                     K := K + 1;
                  end if;
               end loop;
               R := (if Id = N_Str_Is_Well_Formed then Bool (Good) elsif Good then Str (S) else New_Units (U));
            end;
         end;
      when N_Object_From_Entries =>
         declare
            O  : Object_Id;
            It : Object_Id;
            E  : Value;
            Done : Boolean;
         begin
            New_Object (H.all, Ordinary, Object_Proto, O);
            Make_Iterator (Arg (1), It);
            if Pending then
               return;
            end if;
            loop
               Iterator_Step (It, E, Done);
               exit when Done or else Pending;
               if E.Kind = Object_Value then
                  declare
                     A : Atom;
                     K, V : Value;
                  begin
                     K := Get_Index (Oid (E), 0);
                     V := Get_Index (Oid (E), 1);
                     To_Key (K, A);
                     Put (O, A, V);
                  end;
               end if;
            end loop;
            R := Obj (O);
         end;
      when N_Object_Is =>
         R := Bool ((if Arg (1).Kind = Number_Value and then Arg (2).Kind = Number_Value
                     then Interpres.Doubles.Same_Value (Arg (1).P, Arg (2).P)
                     else Strict_Equal (Arg (1), Arg (2))));
      when N_Object_Get_Own_Symbols =>
         declare
            Keys : Object_Id;
         begin
            New_Array (0, Keys);
            if Arg (1).Kind = Object_Value then
               Own_Keys (Oid (Arg (1)), Keys, Enumerable_Only => False, Filter => Symbols_Only);
            end if;
            R := Obj (Keys);
         end;
      when N_Proto_Has_Own | N_Object_Has_Own =>
         declare
            A     : Atom;
            V     : Value;
            Found : Boolean;
            This  : constant Value := (if Id = N_Object_Has_Own then Arg (1) else Call_Native.This);
         begin
            if Id = N_Object_Has_Own and then This.Kind in Undefined | Null_Kind then
               Throw_Type ("Cannot convert undefined or null to object");
               return;
            end if;
            To_Key ((if Id = N_Object_Has_Own then Arg (2) else Arg (1)), A);
            if This.Kind = Object_Value then
               Get_Own (Oid (This), A, This, V, Found);
               R := Bool (Found);
            elsif This.Kind = String_Value then
               R := Bool (A = A_Length or else (Index_Of_String (A) >= 0
                          and then Index_Of_String (A) < Long_Long_Integer (Length (H.all, Sid (This)))));
            else
               R := False_Value;
            end if;
         end;
      when N_Proto_To_String =>
         if This.Kind = Object_Value then
            declare
               T : Value;
            begin
               Get (This, A_To_String_Tag, T);
               if T.Kind = String_Value then
                  R := New_String ("[object " & To_UTF8 (H.all, Sid (T)) & "]");
                  return;
               end if;
            end;
         end if;
         R := New_String
           ((case This.Kind is
               when Undefined | Empty => "[object Undefined]",
               when Null_Kind => "[object Null]",
               when Number_Value => "[object Number]",
               when String_Value => "[object String]",
               when Boolean_Value => "[object Boolean]",
               when Symbol_Value => "[object Symbol]",
               when BigInt_Value => "[object BigInt]",
               when Object_Value =>
                 (case H.Objects (Oid (This)).Class is
                     when Array_Object => "[object Array]",
                     when Arguments_Object => "[object Arguments]",
                     when Script_Function | Native_Function | Bound_Function => "[object Function]",
                     when Error_Object => "[object Error]",
                     when Date_Object => "[object Date]",
                     when RegExp_Object => "[object RegExp]",
                     when Boolean_Object => "[object Boolean]",
                     when Number_Object => "[object Number]",
                     when String_Object => "[object String]",
                     when others => "[object Object]")));
      when N_Proto_Value_Of =>
         R := This;
      when N_Proto_Is_Prototype_Of =>
         R := False_Value;
         if Arg (1).Kind = Object_Value and then This.Kind = Object_Value then
            declare
               P : Object_Id := H.Objects (Oid (Arg (1))).Proto;
            begin
               while P /= 0 loop
                  if P = Oid (This) then
                     R := True_Value;
                     exit;
                  end if;
                  P := H.Objects (P).Proto;
               end loop;
            end;
         end if;
      when N_Proto_Property_Is_Enumerable =>
         declare
            A    : Atom;
            Slot : Slot_Index;
            E    : Shape_Id;
         begin
            To_Key (Arg (1), A);
            R := False_Value;
            if This.Kind = Object_Value then
               if H.Objects (Oid (This)).Class = Array_Object and then Index_Of_String (A) >= 0 then
                  R := Bool (Has_Index (Oid (This), Natural (Index_Of_String (A))));
               else
                  Find_Own (H.all, Oid (This), A, Slot, E);
                  R := Bool (Slot /= 0 and then H.Slots (Slot).Kind /= Empty and then H.Shapes (E).Enumerable);
               end if;
            end if;
         end;

      --------------------------------------------------------------- Function
      when N_Function =>
         Throw_Value (Make_Error (Syntax_Error_Proto, "Function() is not supported"));
      when N_Function_Call =>
         if not Need_Callable (This) then
            return;
         end if;
         declare
            Args : Value_Array (1 .. Natural'Max (0, Argc - 1));
         begin
            for K in Args'Range loop
               Args (K) := Arg (K + 1);
            end loop;
            Call_Value (This, Arg (1), Args, R);
         end;
      when N_Function_Apply =>
         if not Need_Callable (This) then
            return;
         end if;
         if Arg (2).Kind in Undefined | Null_Kind then
            Call_Value (This, Arg (1), No_Args, R);
         elsif Arg (2).Kind = Object_Value then
            Call_Value (This, Arg (1), Values_Of (Oid (Arg (2))), R);
         else
            Throw_Type ("CreateListFromArrayLike called on non-object");
         end if;
      when N_Function_Bind =>
         if not Need_Callable (This) then
            return;
         end if;
         declare
            B : Object_Id;
         begin
            New_Object (H.all, Bound_Function, Function_Proto, B);
            H.Objects (B).Target := Oid (This);
            H.Objects (B).This_Value := Arg (1);
            for K in 2 .. Argc loop
               Set_Element (H.all, B, K - 2, Arg (K));
            end loop;
            R := Obj (B);
         end;
      when N_Function_To_String =>
         if This.Kind = Object_Value and then Is_Callable (This) then
            R := New_Units (Unit_String ("function ") & Function_Name (Oid (This))
                            & Unit_String ("() { [native code] }"));
         else
            Throw_Type ("Function.prototype.toString requires that 'this' be a Function");
         end if;

      ------------------------------------------------------------------ Array
      when N_Array =>
         if Argc = 1 and then Arg (1).Kind = Number_Value then
            declare
               L : constant Unsigned_32 := Interpres.Doubles.To_Uint32 (Arg (1).P);
               A : Object_Id;
            begin
               if Long_Float (L) /= LF (Arg (1)) then
                  Throw_Range ("Invalid array length");
                  return;
               end if;
               if L > 10_000_000 then
                  Out_Of_Memory;
                  return;
               end if;
               New_Array (Natural (L), A);
               R := Obj (A);
            end;
         else
            declare
               Vs : Value_Array (1 .. Argc);
            begin
               for K in Vs'Range loop
                  Vs (K) := Arg (K);
               end loop;
               R := Array_Of (Vs);
            end;
         end if;
         --  A subclass's: new.target's prototype.
         if Construct and then R.Kind = Object_Value and then Proto_For (Array_Proto) /= Array_Proto then
            Set_Proto (H.all, Oid (R), Proto_For (Array_Proto));
         end if;
      when N_Array_Is_Array =>
         R := Bool (Arg (1).Kind = Object_Value and then H.Objects (Oid (Arg (1))).Class = Array_Object);
      when N_Array_From =>
         declare
            A  : Object_Id;
            It : Object_Id;
            V  : Value;
            Done : Boolean;
            F  : constant Value := Arg (2);
            K  : Natural := 0;
         begin
            New_Array (0, A);
            if Arg (1).Kind = String_Value or else Is_Iterable (Arg (1)) then
               Make_Iterator (Arg (1), It);
               while not Pending loop
                  Iterator_Step (It, V, Done);
                  exit when Done or else Pending;
                  if Is_Callable (F) then
                     Call_Value (F, Undefined_Value, [V, Index_Value (K)], V);
                  end if;
                  Push (A, V);
                  K := K + 1;
               end loop;
            elsif Arg (1).Kind = Object_Value then
               for J in 0 .. Length_Of (Oid (Arg (1))) - 1 loop
                  V := Get_Index (Oid (Arg (1)), J);
                  if Is_Callable (F) then
                     Call_Value (F, Undefined_Value, [V, Index_Value (J)], V);
                  end if;
                  exit when Pending;
                  Push (A, V);
               end loop;
            elsif Arg (1).Kind in Undefined | Null_Kind then
               Throw_Type ("undefined is not iterable");
            end if;
            R := Obj (A);
         end;
      when N_Array_Of =>
         declare
            Vs : Value_Array (1 .. Argc);
         begin
            for K in Vs'Range loop
               Vs (K) := Arg (K);
            end loop;
            R := Array_Of (Vs);
         end;
      when N_Array_Push =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            if H.Objects (O).Class = Array_Object then
               for K in 1 .. Argc loop
                  Push (O, Arg (K));
               end loop;
               R := Index_Value (H.Objects (O).Length);
            else
               declare
                  L : Natural := Length_Of (O);
               begin
                  for K in 1 .. Argc loop
                     Set (This, Key_Of (L), Arg (K), True);
                     L := L + 1;
                  end loop;
                  Set (This, A_Length, Index_Value (L), True);
                  R := Index_Value (L);
               end;
            end if;
         end;
      when N_Array_Pop =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            declare
               L : constant Natural := Length_Of (O);
            begin
               if L = 0 then
                  R := Undefined_Value;
               else
                  R := Get_Index (O, L - 1);
                  if H.Objects (O).Class = Array_Object then
                     Set_Length (H.all, O, L - 1);
                  end if;
               end if;
            end;
         end;
      when N_Array_Shift =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 or else H.Objects (O).Class /= Array_Object then
               return;
            end if;
            declare
               L : constant Natural := H.Objects (O).Length;
               B : constant Slot_Index := H.Objects (O).Elements;
            begin
               if L = 0 then
                  return;
               end if;
               R := Get_Index (O, 0);
               for K in 0 .. L - 2 loop
                  H.Slots (B + K) := H.Slots (B + K + 1);
               end loop;
               Set_Length (H.all, O, L - 1);
            end;
         end;
      when N_Array_Unshift =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 or else H.Objects (O).Class /= Array_Object then
               return;
            end if;
            declare
               L : constant Natural := H.Objects (O).Length;
            begin
               Set_Length (H.all, O, L + Argc);
               for K in reverse 0 .. L - 1 loop
                  H.Slots (H.Objects (O).Elements + K + Argc) := H.Slots (H.Objects (O).Elements + K);
               end loop;
               for K in 1 .. Argc loop
                  H.Slots (H.Objects (O).Elements + K - 1) := Arg (K);
               end loop;
               R := Index_Value (L + Argc);
            end;
         end;
      when N_Array_Slice =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            declare
               L     : constant Natural := Length_Of (O);
               From  : constant Natural := Relative (Arg_Integer (1), L);
               To    : constant Natural := Relative (Arg_Integer (2, Long_Long_Integer (L)), L);
               A     : Object_Id;
            begin
               New_Array (0, A);
               for K in From .. To - 1 loop
                  if Has_Index (O, K) then
                     Set_Element (H.all, A, K - From, Get_Index (O, K));
                  else
                     Set_Length (H.all, A, K - From + 1);
                  end if;
               end loop;
               R := Obj (A);
            end;
         end;
      when N_Array_Splice =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 or else H.Objects (O).Class /= Array_Object then
               return;
            end if;
            declare
               Old   : constant Value_Array := Values_Of (O);
               L     : constant Natural := Old'Length;
               Start : constant Natural := Relative (Arg_Integer (1), L);
               Count : constant Natural :=
                 (if Argc = 0 then 0
                  elsif Argc = 1 then L - Start
                  else Natural (Long_Long_Integer'Max (0, Long_Long_Integer'Min (Arg_Integer (2),
                                                                                Long_Long_Integer (L - Start)))));
               Ins   : constant Natural := Natural'Max (0, Argc - 2);
               Removed : Value_Array (1 .. Count);
               New_L : constant Natural := L - Count + Ins;
            begin
               for K in 1 .. Count loop
                  Removed (K) := Old (Start + K);
               end loop;
               Set_Length (H.all, O, New_L);
               for K in 0 .. Ins - 1 loop
                  H.Slots (H.Objects (O).Elements + Start + K) := Arg (K + 3);
               end loop;
               for K in Start + Count .. L - 1 loop
                  H.Slots (H.Objects (O).Elements + K - Count + Ins) := Old (K + 1);
               end loop;
               R := Array_Of (Removed);
            end;
         end;
      when N_Array_Concat =>
         declare
            A : Object_Id;
         begin
            New_Array (0, A);
            for J in 0 .. Argc loop
               declare
                  V : constant Value := (if J = 0 then This else Arg (J));
               begin
                  if V.Kind = Object_Value and then H.Objects (Oid (V)).Class = Array_Object then
                     declare
                        Base_L : constant Natural := H.Objects (A).Length;
                     begin
                        for K in 0 .. H.Objects (Oid (V)).Length - 1 loop
                           Set_Element (H.all, A, Base_L + K,
                                        (if Has_Index (Oid (V), K) then Get_Index (Oid (V), K) else Empty_Value));
                           exit when Pending;
                        end loop;
                     end;
                  else
                     Push (A, V);
                  end if;
               end;
            end loop;
            R := Obj (A);
         end;
      when N_Array_Join | N_Array_To_String =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            if JSON_Depth > 100 then
               R := Str (A_Empty);
               return;
            end if;
            JSON_Depth := JSON_Depth + 1;
            declare
               Sep  : constant String_Id :=
                 (if Id = N_Array_Join and then Arg (1).Kind not in Undefined | Empty then Arg_String (1)
                  else Atom_Of (","));
               L    : constant Natural := Length_Of (O);
               Acc  : String_Id := A_Empty;
            begin
               for K in 0 .. L - 1 loop
                  if K > 0 then
                     Concat (H.all, Acc, Sep, Acc);
                  end if;
                  declare
                     E : constant Value := Get_Index (O, K);
                     S : String_Id;
                  begin
                     if E.Kind not in Undefined | Null_Kind | Empty then
                        To_String (E, S);
                        exit when Pending;
                        Concat (H.all, Acc, S, Acc);
                     end if;
                  end;
               end loop;
               R := Str (Acc);
            end;
            JSON_Depth := JSON_Depth - 1;
         end;
      when N_Array_Reverse =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 or else H.Objects (O).Class /= Array_Object then
               R := This;
               return;
            end if;
            declare
               L : constant Natural := H.Objects (O).Length;
               B : constant Slot_Index := H.Objects (O).Elements;
            begin
               for K in 0 .. L / 2 - 1 loop
                  declare
                     T : constant Value := H.Slots (B + K);
                  begin
                     H.Slots (B + K) := H.Slots (B + L - 1 - K);
                     H.Slots (B + L - 1 - K) := T;
                  end;
               end loop;
            end;
            R := This;
         end;
      when N_Array_Index_Of | N_Array_Last_Index_Of | N_Array_Includes =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            declare
               L : constant Natural := Length_Of (O);
            begin
               R := (if Id = N_Array_Includes then False_Value else Int_Value (-1));
               if L = 0 then
                  return;
               end if;
               if Id = N_Array_Last_Index_Of then
                  declare
                     From : constant Long_Long_Integer := Arg_Integer (2, Long_Long_Integer (L) - 1);
                     Start : constant Long_Long_Integer :=
                       (if From < 0 then Long_Long_Integer (L) + From else Long_Long_Integer'Min (From,
                         Long_Long_Integer (L) - 1));
                  begin
                     for K in reverse 0 .. Start loop
                        if Has_Index (O, Natural (K)) and then Strict_Equal (Get_Index (O, Natural (K)), Arg (1)) then
                           R := Int_Value (K);
                           return;
                        end if;
                     end loop;
                  end;
               else
                  for K in Relative (Arg_Integer (2), L) .. L - 1 loop
                     if Id = N_Array_Includes then
                        if Same_Value_Zero (Get_Index (O, K), Arg (1)) then
                           R := True_Value;
                           return;
                        end if;
                     elsif Has_Index (O, K) and then Strict_Equal (Get_Index (O, K), Arg (1)) then
                        R := Index_Value (K);
                        return;
                     end if;
                  end loop;
               end if;
            end;
         end;
      when N_Array_Map | N_Array_Filter | N_Array_For_Each | N_Array_Some | N_Array_Every | N_Array_Find
         | N_Array_Find_Index | N_Array_Find_Last | N_Array_Find_Last_Index =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O /= 0 then
               Iterate_Callback (O, Arg (1), Id);
            end if;
         end;
      when N_Array_Reduce | N_Array_Reduce_Right =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 or else not Need_Callable (Arg (1)) then
               return;
            end if;
            declare
               L     : constant Natural := Length_Of (O);
               Acc   : Value := Arg (2);
               Have  : Boolean := Argc >= 2;
            begin
               for J in 0 .. L - 1 loop
                  declare
                     K : constant Natural := (if Id = N_Array_Reduce then J else L - 1 - J);
                  begin
                     if Has_Index (O, K) then
                        if not Have then
                           Acc := Get_Index (O, K);
                           Have := True;
                        else
                           Call_Value (Arg (1), Undefined_Value, [Acc, Get_Index (O, K), Index_Value (K), Obj (O)],
                             Acc);
                           exit when Pending;
                        end if;
                     end if;
                  end;
               end loop;
               if not Have then
                  Throw_Type ("Reduce of empty array with no initial value");
                  return;
               end if;
               R := Acc;
            end;
         end;
      when N_Array_Sort =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            if Arg (1).Kind not in Undefined | Empty and then not Is_Callable (Arg (1)) then
               Throw_Type ("The comparison function must be either a function or undefined");
               return;
            end if;
            declare
               Vs    : Value_Array := Values_Of (O);
               Holes : Natural := 0;
               N     : Natural := 0;
            begin
               for K in Vs'Range loop
                  if Has_Index (O, K - 1) then
                     N := N + 1;
                     Vs (N) := Vs (K);
                  else
                     Holes := Holes + 1;
                  end if;
               end loop;
               Sort_Values (Vs (1 .. N), (if Is_Callable (Arg (1)) then Arg (1) else Undefined_Value));
               for K in 1 .. N loop
                  Set_Index (O, K - 1, Vs (K));
               end loop;
               for K in N .. N + Holes - 1 loop
                  if H.Objects (O).Class = Array_Object then
                     Set_Element (H.all, O, K, Empty_Value);
                  end if;
               end loop;
               R := This;
            end;
         end;
      when N_Array_Fill =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            declare
               L    : constant Natural := Length_Of (O);
               From : constant Natural := Relative (Arg_Integer (2), L);
               To   : constant Natural := Relative (Arg_Integer (3, Long_Long_Integer (L)), L);
            begin
               for K in From .. To - 1 loop
                  Set_Index (O, K, (if Argc >= 1 then Arg (1) else Undefined_Value));
               end loop;
               R := This;
            end;
         end;
      when N_Array_Flat | N_Array_Flat_Map =>
         declare
            O : constant Object_Id := This_Object;
            A : Object_Id;
         begin
            if O = 0 then
               return;
            end if;
            New_Array (0, A);
            if Id = N_Array_Flat then
               Flatten (A, O, Arg_Integer (1, 1));
            else
               if not Need_Callable (Arg (1)) then
                  return;
               end if;
               for K in 0 .. Length_Of (O) - 1 loop
                  declare
                     V : Value;
                  begin
                     Call_Value (Arg (1), Arg (2), [Get_Index (O, K), Index_Value (K), Obj (O)], V);
                     exit when Pending;
                     if V.Kind = Object_Value and then H.Objects (Oid (V)).Class = Array_Object then
                        Flatten (A, Oid (V), 0);
                     else
                        Push (A, V);
                     end if;
                  end;
               end loop;
            end if;
            R := Obj (A);
         end;
      when N_Array_At =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O = 0 then
               return;
            end if;
            declare
               L : constant Long_Long_Integer := Long_Long_Integer (Length_Of (O));
               K : Long_Long_Integer := Arg_Integer (1);
            begin
               if K < 0 then
                  K := K + L;
               end if;
               R := (if K in 0 .. L - 1 then Get_Index (O, Natural (K)) else Undefined_Value);
            end;
         end;
      when N_Array_Keys | N_Array_Values | N_Array_Entries =>
         declare
            O : constant Object_Id := This_Object;
         begin
            if O /= 0 then
               Make_Iterator_Of (O, (case Id is when N_Array_Keys => 1, when N_Array_Entries => 2, when others => 0));
            end if;
         end;
      when N_Iterator_Next =>
         declare
            O    : Object_Id;
            V    : Value;
            Done : Boolean;
         begin
            if This.Kind /= Object_Value or else H.Objects (Oid (This)).Class /= Iterator_Object then
               Throw_Type ("next method called on an incompatible receiver");
               return;
            end if;
            Iterator_Step (Oid (This), V, Done);
            New_Object (H.all, Ordinary, Object_Proto, O);
            Put (O, Atom_Of ("value"), V);
            Put (O, Atom_Of ("done"), Bool (Done));
            R := Obj (O);
         end;
      when N_Iterator_Self =>
         R := This;
      ----------------------------------------------------------------- generators
      when N_Gen_Next | N_Gen_Return | N_Gen_Throw =>
         declare
            G  : Natural := 0;
            K  : Outcome_Kind;
            V  : Value;
         begin
            if This.Kind = Object_Value and then H.Objects (Oid (This)).Class = Generator_Object then
               G := H.Objects (Oid (This)).Native;
            end if;
            if G = 0 or else G > Gen_Count then
               Throw_Type ("next method called on incompatible receiver");
               return;
            end if;
            if Gens (G).Obj /= Oid (This) then
               G := 0;   --  a finished one (its record reused)
            end if;
            if G /= 0 and then Gens (G).State = Gen_Running then
               Throw_Type ("Generator is already running");
               return;
            end if;
            if G = 0 or else Gens (G).State = Gen_Done
              or else (Gens (G).State = Gen_Start and then Id /= N_Gen_Next)
              or else Id = N_Gen_Return
            then
               if G /= 0 and then Id /= N_Gen_Next then
                  Free_Coroutine (G);
               end if;
               if Id = N_Gen_Throw then
                  Throw_Value (Arg (1));
                  return;
               end if;
               R := Iter_Result ((if Id = N_Gen_Return then Arg (1) else Undefined_Value), True);
               return;
            end if;
            Resume (G, Arg (1), Id = N_Gen_Throw, K, V);
            case K is
               when Threw =>
                  Free_Coroutine (G);
               when Returned =>
                  Free_Coroutine (G);
                  R := Iter_Result (V, True);
               when Yielded =>
                  R := Iter_Result (V, False);
            end case;
         end;

      ----------------------------------------------------------------- Promise
      when N_Promise =>
         if not Construct then
            Throw_Type ("Promise constructor cannot be invoked without 'new'");
            return;
         end if;
         if not Is_Callable (Arg (1)) then
            Throw_Type ("Promise resolver " & Atom_Text (Type_Name (Arg (1))) & " is not a function");
            return;
         end if;
         declare
            P        : Object_Id;
            Res, Rej : Object_Id;
            Ignored  : Value;
         begin
            New_Promise (P, Proto_For (Promise_Proto));
            Make_Resolvers (P, Res, Rej);
            Call_Value (Arg (1), Undefined_Value, [Obj (Res), Obj (Rej)], Ignored);
            if Pending and then not Fatal then
               declare
                  E : constant Value := Exc;
               begin
                  Pending := False;
                  if H.Objects (H.Objects (Res).Home).Native = 0 then
                     H.Objects (H.Objects (Res).Home).Native := 1;
                     Reject_Promise (P, E);
                  end if;
               end;
            end if;
            R := Obj (P);
         end;
      when N_Promise_Then | N_Promise_Catch | N_Promise_Finally =>
         if This.Kind /= Object_Value or else H.Objects (Oid (This)).Class /= Promise_Object then
            Throw_Type ("Method Promise.prototype.then called on incompatible receiver");
            return;
         end if;
         declare
            D : Object_Id;
         begin
            New_Promise (D);
            case Id is
               when N_Promise_Then =>
                  Perform_Then (Oid (This), Arg (1), Arg (2), Obj (D));
               when N_Promise_Catch =>
                  Perform_Then (Oid (This), Undefined_Value, Arg (1), Obj (D));
               when others =>
                  if Is_Callable (Arg (1)) then
                     Perform_Then (Oid (This), Obj (Helper (N_Finally_Ful, Oid (Arg (1)))),
                                   Obj (Helper (N_Finally_Rej, Oid (Arg (1)))), Obj (D));
                  else
                     Perform_Then (Oid (This), Arg (1), Arg (1), Obj (D));
                  end if;
            end case;
            R := Obj (D);
         end;
      when N_Finally_Ful | N_Finally_Rej =>
         declare
            G  : constant Object_Id := Oid (Stack (First - 2));
            Ig : Value;
         begin
            Call_Value (Obj (H.Objects (G).Target), Undefined_Value, No_Args, Ig);
            if Pending then
               return;
            end if;
            if Id = N_Finally_Ful then
               R := Arg (1);
            else
               Throw_Value (Arg (1));
            end if;
         end;
      when N_Promise_Resolve_S =>
         R := Obj (To_Promise (Arg (1)));
      when N_Promise_Reject_S =>
         declare
            P : Object_Id;
         begin
            New_Promise (P);
            Reject_Promise (P, Arg (1));
            R := Obj (P);
         end;
      when N_Promise_With_Resolvers =>
         declare
            P, Res, Rej, O : Object_Id;
         begin
            New_Promise (P);
            Make_Resolvers (P, Res, Rej);
            New_Object (H.all, Ordinary, Object_Proto, O);
            Put (O, Atom_Of ("promise"), Obj (P));
            Put (O, Atom_Of ("resolve"), Obj (Res));
            Put (O, Atom_Of ("reject"), Obj (Rej));
            R := Obj (O);
         end;
      when N_Resolve_Fn | N_Reject_Fn =>
         declare
            G    : constant Object_Id := Oid (Stack (First - 2));
            Flag : constant Object_Id := H.Objects (G).Home;
         begin
            if H.Objects (Flag).Native = 0 then
               H.Objects (Flag).Native := 1;
               if Id = N_Resolve_Fn then
                  Resolve_Promise (H.Objects (G).Target, Arg (1));
               else
                  Reject_Promise (H.Objects (G).Target, Arg (1));
               end if;
            end if;
         end;
      when N_Async_Ful | N_Async_Rej =>
         declare
            G : constant Object_Id := Oid (Stack (First - 2));
         begin
            Async_Step (Natural (LF (H.Objects (G).This_Value)), Arg (1), Id = N_Async_Rej);
         end;
      when N_Promise_All | N_Promise_All_Settled | N_Promise_Race | N_Promise_Any =>
         declare
            P, Res, Rej, St, Results, It : Object_Id;
            E    : Value;
            Done : Boolean;
            I    : Natural := 0;
            Kind : constant Natural :=
              (case Id is when N_Promise_All => 0, when N_Promise_All_Settled => 1, when others => 3);
         begin
            New_Promise (P);
            R := Obj (P);
            Make_Resolvers (P, Res, Rej);
            New_Array (0, Results);
            New_Object (H.all, Ordinary, 0, St);
            H.Objects (St).Target := Results;
            H.Objects (St).Home := P;
            H.Objects (St).Length := 1;
            Make_Iterator (Arg (1), It);
            if Pending then
               E := Exc;
               Pending := False;
               Reject_Promise (P, E);
               return;
            end if;
            loop
               Iterator_Step (It, E, Done);
               exit when Done or else Pending;
               declare
                  Q : constant Object_Id := To_Promise (E);
                  function Elem (K : Natural) return Value is
                     F : constant Object_Id := Helper (N_All_Elem, St);
                     Once : Object_Id;
                  begin
                     New_Object (H.all, Ordinary, 0, Once);
                     H.Objects (F).Home := Once;
                     H.Objects (F).Length := K;
                     H.Objects (F).This_Value := Int_Value (Long_Long_Integer (I));
                     return Obj (F);
                  end Elem;
               begin
                  if Id = N_Promise_Race then
                     Perform_Then (Q, Obj (Res), Obj (Rej), Undefined_Value);
                  else
                     Push (Results, Undefined_Value);
                     H.Objects (St).Length := H.Objects (St).Length + 1;
                     case Kind is
                        when 0 => Perform_Then (Q, Elem (0), Obj (Rej), Undefined_Value);
                        when 1 => Perform_Then (Q, Elem (1), Elem (2), Undefined_Value);
                        when others => Perform_Then (Q, Obj (Res), Elem (3), Undefined_Value);
                     end case;
                  end if;
               end;
               I := I + 1;
            end loop;
            if Pending then
               E := Exc;
               Pending := False;
               Reject_Promise (P, E);
               return;
            end if;
            if Id /= N_Promise_Race then
               All_Done (St, Kind);
            end if;
         end;
      when N_All_Elem =>
         declare
            F    : constant Object_Id := Oid (Stack (First - 2));
            St   : constant Object_Id := H.Objects (F).Target;
            K    : constant Natural := H.Objects (F).Length;
            Idx  : constant Natural := Natural (LF (H.Objects (F).This_Value));
            V    : Value := Arg (1);
         begin
            if H.Objects (H.Objects (F).Home).Native /= 0 then
               return;
            end if;
            H.Objects (H.Objects (F).Home).Native := 1;
            if K in 1 .. 2 then
               declare
                  O : Object_Id;
               begin
                  New_Object (H.all, Ordinary, Object_Proto, O);
                  Put (O, Atom_Of ("status"), New_String ((if K = 1 then "fulfilled" else "rejected")));
                  Put (O, Atom_Of ((if K = 1 then "value" else "reason")), V);
                  V := Obj (O);
               end;
            end if;
            Set_Element (H.all, H.Objects (St).Target, Idx, V);
            All_Done (St, (if K = 3 then 3 else 0));
         end;

      ----------------------------------------------------------------- timers
      when N_Set_Timeout | N_Set_Interval | N_Set_Immediate =>
         if not Is_Callable (Arg (1)) then
            Throw_Type ("The ""callback"" argument must be of type function. Received "
                        & Atom_Text (Type_Name (Arg (1))));
            return;
         end if;
         declare
            Slot : Natural := 0;
            A    : Object_Id;
            T    : Object_Id;
            Ms   : Long_Float := (if Id = N_Set_Immediate then 0.0 else Arg_Number (2));
            Rest : constant Positive := (if Id = N_Set_Immediate then 2 else 3);
         begin
            if Ms /= Ms or else Ms < 1.0 or else Ms > 2.0 ** 31 - 1.0 then      --  (as Node)
               Ms := (if Id = N_Set_Immediate then 0.0 else 1.0);
            end if;
            for K in 1 .. Timer_Count loop
               if not Timers (K).Live then
                  Slot := K;
                  exit;
               end if;
            end loop;
            if Slot = 0 then
               if Timer_Count = Max_Timers then
                  Throw_Range ("too many timers");
                  return;
               end if;
               Timer_Count := Timer_Count + 1;
               Slot := Timer_Count;
            end if;
            New_Array (0, A);
            for K in Rest .. Argc loop
               Push (A, Arg (K));
            end loop;
            Timer_Seq := Timer_Seq + 1;
            Timers (Slot) := (Id => Timer_Seq, Due => Virtual_Now + Ms, Seq => Timer_Seq, Fn => Arg (1), Args => A,
                              Interval => Ms, Repeat => Id = N_Set_Interval, Live => True, Ref => True);
            New_Object (H.all, Ordinary, Timeout_Proto, T);
            H.Objects (T).Native := Timer_Seq;
            R := Obj (T);
         end;
      when N_Clear_Timer | N_Timer_Unref | N_Timer_Ref | N_Timer_Has_Ref =>
         declare
            V : constant Value := (if Id = N_Clear_Timer then Arg (1) else This);
            N : Natural := 0;
         begin
            if V.Kind = Object_Value then
               N := H.Objects (Oid (V)).Native;
            elsif V.Kind = Number_Value and then LF (V) >= 1.0 and then LF (V) < 1.0E9 then
               N := Natural (LF (V));
            end if;
            R := (if Id = N_Timer_Has_Ref then False_Value else This);
            for K in 1 .. Timer_Count loop
               if Timers (K).Live and then Timers (K).Id = N then
                  case Id is
                     when N_Clear_Timer => Timers (K).Live := False;
                        R := Undefined_Value;
                     when N_Timer_Unref => Timers (K).Ref := False;
                     when N_Timer_Ref => Timers (K).Ref := True;
                     when others => R := Bool (Timers (K).Ref);
                  end case;
               end if;
            end loop;
            if Id = N_Clear_Timer then
               R := Undefined_Value;
            end if;
         end;
      when N_Queue_Microtask =>
         if not Is_Callable (Arg (1)) then
            Throw_Type ("The ""callback"" argument must be of type function.");
            return;
         end if;
         Enqueue ((Kind => Call_Job, A => Arg (1), others => <>));
      when N_Binding_Get | N_Export_Get =>
         declare
            G : constant Object_Id := Oid (Stack (First - 2));
         begin
            if Id = N_Export_Get then
               Get (Obj (H.Objects (G).Target), Sid (H.Objects (G).This_Value), R);
            else
               R := H.Slots (H.Contexts (H.Objects (G).Context).Slots + Natural (LF (H.Objects (G).This_Value)));
               if R.Kind = Empty then
                  R := Undefined_Value;
                  Throw_Reference ("Cannot access '" & Atom_Text (H.Objects (G).Code) & "' before initialization");
               end if;
            end if;
         end;
      when N_String_Iterator =>
         if This.Kind in Undefined | Null_Kind then
            Throw_Type ("String.prototype[Symbol.iterator] called on null or undefined");
            return;
         end if;
         declare
            S  : String_Id;
            It : Object_Id;
         begin
            To_String (This, S);
            Make_Iterator (Str (S), It);
            R := Obj (It);
         end;

      ----------------------------------------------------------------- Symbol
      when N_Symbol =>
         if Construct then
            Throw_Type ("Symbol is not a constructor");
            return;
         end if;
         if Arg (1).Kind in Undefined | Empty then
            New_Symbol (0, False, R);
         else
            New_Symbol (Arg_String (1), True, R);
         end if;
      when N_Symbol_For =>
         declare
            D : constant String_Id := Arg_String (1);
         begin
            for K in 1 .. Symbol_Count loop
               if Symbols (K).Registered and then Same_String (H.all, Symbols (K).Desc, D) then
                  R := (Symbol_Value, Unsigned_64 (K));
                  return;
               end if;
            end loop;
            New_Symbol (D, True, R);
            if R.Kind = Symbol_Value then
               Symbols (Natural (R.P)).Registered := True;
            end if;
         end;
      when N_Symbol_Key_For =>
         if Arg (1).Kind /= Symbol_Value then
            Throw_Type (Atom_Text (Type_Name (Arg (1))) & " is not a symbol");
            return;
         end if;
         R := (if Symbols (Natural (Arg (1).P)).Registered then Str (Symbols (Natural (Arg (1).P)).Desc)
               else Undefined_Value);
      when N_Symbol_To_String | N_Symbol_Value_Of | N_Symbol_Description =>
         declare
            V : constant Value :=
              (if This.Kind = Symbol_Value then This
               elsif This.Kind = Object_Value and then H.Objects (Oid (This)).Class = Symbol_Object
               then H.Objects (Oid (This)).This_Value else Undefined_Value);
         begin
            if V.Kind /= Symbol_Value then
               Throw_Type ("Symbol.prototype method called on an incompatible receiver");
               return;
            end if;
            case Id is
               when N_Symbol_To_String => R := New_String (Symbol_Text (Natural (V.P)));
               when N_Symbol_Value_Of => R := V;
               when others =>
                  R := (if Symbols (Natural (V.P)).Has_Desc then Str (Symbols (Natural (V.P)).Desc)
                        else Undefined_Value);
            end case;
         end;

      ----------------------------------------------------------------- Map, Set, WeakMap, WeakSet
      when N_Map | N_Set | N_Weak_Map | N_Weak_Set =>
         declare
            Class : constant Object_Class :=
              (case Id is
                  when N_Map => Map_Object, when N_Set => Set_Object,
                  when N_Weak_Map => Weak_Map_Object, when others => Weak_Set_Object);
            Proto : constant Object_Id :=
              (case Id is
                  when N_Map => Map_Proto, when N_Set => Set_Proto_Obj,
                  when N_Weak_Map => Weak_Map_Proto, when others => Weak_Set_Proto);
            Pairs : constant Boolean := Class in Map_Object | Weak_Map_Object;
            Weak  : constant Boolean := Class in Weak_Map_Object | Weak_Set_Object;
            M, It : Object_Id;
            E, K, V : Value;
            Done  : Boolean;
         begin
            if not Construct then
               Throw_Type ("Constructor " & (case Id is when N_Map => "Map", when N_Set => "Set",
                           when N_Weak_Map => "WeakMap", when others => "WeakSet") & " requires 'new'");
               return;
            end if;
            New_Object (H.all, Class, Proto_For (Proto), M);
            Collection_Init (M, Pairs);
            R := Obj (M);
            if Arg (1).Kind in Undefined | Null_Kind | Empty then
               return;
            end if;
            Make_Iterator (Arg (1), It);
            while not Pending loop
               Iterator_Step (It, E, Done);
               exit when Done or else Pending;
               if Pairs then
                  if E.Kind /= Object_Value then
                     Throw_Type ("Iterator value " & Atom_Text (Type_Name (E)) & " is not an entry object");
                     return;
                  end if;
                  Get (E, Atom_Of ("0"), K);
                  Get (E, Atom_Of ("1"), V);
               else
                  K := E;
                  V := Undefined_Value;
               end if;
               if Weak and then K.Kind /= Object_Value then
                  Throw_Type ("Invalid value used " & (if Pairs then "as weak map key" else "in weak set"));
                  return;
               end if;
               Collection_Put (M, K, V);
            end loop;
         end;
      when N_Coll_Get .. N_Coll_Entries =>
         declare
            M : constant Object_Id := (if This.Kind = Object_Value then Oid (This) else 0);
            C : constant Object_Class := (if M /= 0 then H.Objects (M).Class else Ordinary);
            Pairs : constant Boolean := C in Map_Object | Weak_Map_Object;
         begin
            if C not in Map_Object | Set_Object | Weak_Map_Object | Weak_Set_Object
              or else (Id in N_Coll_Get | N_Coll_Set and then not Pairs)
              or else (Id = N_Coll_Add and then Pairs)
            then
               Throw_Type ("Method called on incompatible receiver " & (if This.Kind = Object_Value
                           then "#<Object>" else Atom_Text (Type_Name (This))));
               return;
            end if;
            case Id is
               when N_Coll_Get =>
                  declare
                     N : constant Natural := Find_Entry (M, Arg (1));
                  begin
                     R := (if N = 0 then Undefined_Value else Element (H.all, H.Objects (M).Home, N - 1));
                  end;
               when N_Coll_Set | N_Coll_Add =>
                  if C in Weak_Map_Object | Weak_Set_Object and then Arg (1).Kind /= Object_Value then
                     Throw_Type ("Invalid value used " & (if Pairs then "as weak map key" else "in weak set"));
                     return;
                  end if;
                  Collection_Put (M, Arg (1), Arg (2));
                  R := This;
               when N_Coll_Has =>
                  R := Bool (Find_Entry (M, Arg (1)) /= 0);
               when N_Coll_Delete =>
                  R := Bool (Collection_Delete (M, Arg (1)));
               when N_Coll_Clear =>
                  for K in 0 .. H.Objects (H.Objects (M).Target).Length - 1 loop
                     Set_Element (H.all, H.Objects (M).Target, K, Empty_Value);
                  end loop;
                  H.Objects (M).Size := 0;
               when N_Coll_Size =>
                  R := Int_Value (Long_Long_Integer (H.Objects (M).Size));
               when N_Coll_For_Each =>
                  if not Is_Callable (Arg (1)) then
                     Throw_Type (Atom_Text (Type_Name (Arg (1))) & " is not a function");
                     return;
                  end if;
                  declare
                     K   : Natural := 0;
                     Ign : Value;
                     KV  : Value;
                     It  : Object_Id;
                  begin
                     --  An iterator over it, so that the collector leaves the
                     --  entries where they are. It counts them too: it is in use.
                     New_Object (H.all, Iterator_Object, Set_Iterator_Proto, It);
                     H.Objects (It).This_Value := This;
                     while K < H.Objects (H.Objects (M).Target).Length and then not Pending loop
                        KV := Element (H.all, H.Objects (M).Target, K);
                        if KV.Kind /= Empty then
                           Call_Value (Arg (1), Arg (2),
                                       [(if Pairs then Element (H.all, H.Objects (M).Home, K) else KV), KV, This],
                                       Ign);
                        end if;
                        K := H.Objects (It).Native + 1;
                        H.Objects (It).Native := K;
                     end loop;
                  end;
               when others =>
                  declare
                     It : Object_Id;
                  begin
                     New_Object (H.all, Iterator_Object,
                                 (if Pairs then Map_Iterator_Proto else Set_Iterator_Proto), It);
                     H.Objects (It).This_Value := This;
                     H.Objects (It).Home :=
                       (case Id is
                           when N_Coll_Keys => (if Pairs then 10 else 11),
                           when N_Coll_Values => 11,
                           when others => 12);
                     R := Obj (It);
                  end;
            end case;
         end;

      ----------------------------------------------------------------- String
      when N_String =>
         declare
            S : String_Id;
         begin
            if not Construct and then Arg (1).Kind = Symbol_Value then
               R := New_String (Symbol_Text (Natural (Arg (1).P)));
               return;
            end if;
            if Argc = 0 then
               S := A_Empty;
            else
               To_String (Arg (1), S);
            end if;
            if Construct then
               declare
                  O : Object_Id;
               begin
                  New_Object (H.all, String_Object, String_Proto, O);
                  H.Objects (O).This_Value := Str (S);
                  R := Obj (O);
               end;
            else
               R := Str (S);
            end if;
         end;
      when N_String_From_Char_Code =>
         declare
            U : Unit_Array (1 .. Argc);
         begin
            for K in 1 .. Argc loop
               U (K) := Code_Unit (Interpres.Doubles.To_Uint32 (To_Bits (Arg_Number (K))) and 16#FFFF#);
            end loop;
            R := New_Units (U);
         end;
      when N_String_From_Code_Point =>
         declare
            U : Unit_Array (1 .. Argc * 2);
            N : Natural := 0;
         begin
            for K in 1 .. Argc loop
               declare
                  X : constant Long_Float := Arg_Number (K);
               begin
                  if X /= Long_Float'Floor (X) or else X < 0.0 or else X > 1_114_111.0 then
                     Throw_Range ("Invalid code point " & Number_Text (To_Bits (X)));
                     return;
                  end if;
                  declare
                     C : constant Natural := Natural (X);
                  begin
                     if C >= 16#10000# then
                        N := N + 2;
                        U (N - 1) := Code_Unit (16#D800# + (C - 16#10000#) / 1024);
                        U (N) := Code_Unit (16#DC00# + (C - 16#10000#) mod 1024);
                     else
                        N := N + 1;
                        U (N) := Code_Unit (C);
                     end if;
                  end;
               end;
            end loop;
            R := New_Units (U (1 .. N));
         end;
      when N_Str_Char_At | N_Str_Char_Code_At | N_Str_Code_Point_At | N_Str_At =>
         declare
            S : constant String_Id := This_String;
            L : constant Long_Long_Integer := Long_Long_Integer (Length (H.all, S));
            K : Long_Long_Integer := Arg_Integer (1);
         begin
            if Pending then
               return;
            end if;
            if Id = N_Str_At and then K < 0 then
               K := K + L;
            end if;
            if K < 0 or else K >= L then
               R := (case Id is
                        when N_Str_Char_At => Str (A_Empty),
                        when N_Str_Char_Code_At => NaN_Value,
                        when others => Undefined_Value);
               return;
            end if;
            declare
               C : constant Code_Unit := Unit (H.all, S, Positive (K + 1));
            begin
               case Id is
                  when N_Str_Char_At | N_Str_At =>
                     R := New_Units ([1 => C]);
                  when N_Str_Char_Code_At =>
                     R := Int_Value (Long_Long_Integer (C));
                  when others =>
                     if C in 16#D800# .. 16#DBFF# and then K + 1 < L
                       and then Unit (H.all, S, Positive (K + 2)) in 16#DC00# .. 16#DFFF#
                     then
                        R := Int_Value (16#10000# + (Long_Long_Integer (C) - 16#D800#) * 1024
                                        + Long_Long_Integer (Unit (H.all, S, Positive (K + 2))) - 16#DC00#);
                     else
                        R := Int_Value (Long_Long_Integer (C));
                     end if;
               end case;
            end;
         end;
      when N_Str_Index_Of | N_Str_Last_Index_Of | N_Str_Includes | N_Str_Starts_With | N_Str_Ends_With =>
         declare
            S   : constant String_Id := This_String;
            Ndl : constant Unit_Array := Units (Arg_String (1));
            L   : constant Natural := Length (H.all, S);
            --  The position first: it may run script, and the units may move.
            Pos : constant Long_Float :=
              (if Arg (2).Kind in Undefined | Empty
               then (if Id = N_Str_Ends_With or else Id = N_Str_Last_Index_Of then Long_Float (L) else 0.0)
               else Arg_Number (2));
            P   : constant Natural :=
              (if Id = N_Str_Last_Index_Of and then Pos /= Pos then L
               else Relative (Long_Long_Integer'Max (0, To_Integer (Pos)), L));
            F   : constant Natural := H.Strings (S).First;
            Hay : Unit_Array renames H.Units (F .. F + L - 1);
         begin
            if Pending then
               return;
            end if;
            case Id is
               when N_Str_Index_Of =>
                  R := Int_Value (Long_Long_Integer (Index_In (Hay, Ndl, P)));
               when N_Str_Last_Index_Of =>
                  R := Int_Value (Long_Long_Integer (Last_Index_In (Hay, Ndl, P)));
               when N_Str_Includes =>
                  R := Bool (Index_In (Hay, Ndl, P) >= 0);
               when N_Str_Starts_With =>
                  R := Bool (P + Ndl'Length <= L and then Hay (F + P .. F + P + Ndl'Length - 1) = Ndl);
               when others =>
                  R := Bool (Ndl'Length <= P and then Hay (F + P - Ndl'Length .. F + P - 1) = Ndl);
            end case;
         end;
      when N_Str_Slice =>
         declare
            S : constant String_Id := This_String;
            L : constant Natural := Length (H.all, S);
         begin
            R := Str_Slice (S, Relative (Arg_Integer (1), L), Relative (Arg_Integer (2, Long_Long_Integer (L)), L));
         end;
      when N_Str_Substring =>
         declare
            S : constant String_Id := This_String;
            L : constant Natural := Length (H.all, S);
            A : constant Natural := Natural (Long_Long_Integer'Max (0, Long_Long_Integer'Min (Arg_Integer (1),
              Long_Long_Integer (L))));
            B : constant Natural := Natural (Long_Long_Integer'Max (0, Long_Long_Integer'Min (Arg_Integer (2,
              Long_Long_Integer (L)), Long_Long_Integer (L))));
         begin
            R := Str_Slice (S, Natural'Min (A, B), Natural'Max (A, B));
         end;
      when N_Str_Substr =>
         declare
            S     : constant String_Id := This_String;
            L     : constant Natural := Length (H.all, S);
            Start : constant Natural := Relative (Arg_Integer (1), L);
            Len   : constant Long_Long_Integer := Arg_Integer (2, Long_Long_Integer (L));
         begin
            R := Str_Slice (S, Start, Natural (Long_Long_Integer'Min
                              (Long_Long_Integer (L), Long_Long_Integer (Start) + Long_Long_Integer'Max (0, Len))));
         end;
      when N_Str_To_Upper | N_Str_To_Lower =>
         R := New_Units (Case_Map (This_String, Id = N_Str_To_Upper));
      when N_Str_Trim | N_Str_Trim_Start | N_Str_Trim_End =>
         declare
            U : constant Unit_Array := Units (This_String);
            A : Natural := U'First;
            B : Natural := U'Last;
         begin
            if Id /= N_Str_Trim_End then
               while A <= B and then Is_White (U (A)) loop
                  A := A + 1;
               end loop;
            end if;
            if Id /= N_Str_Trim_Start then
               while B >= A and then Is_White (U (B)) loop
                  B := B - 1;
               end loop;
            end if;
            R := New_Units (U (A .. B));
         end;
      when N_Str_Split =>
         declare
            S   : constant String_Id := This_String;
            U   : constant Unit_Array := Units (S);
            A   : Object_Id;
            Lim : constant Long_Long_Integer :=
              (if Arg (2).Kind in Undefined | Empty then 4_294_967_295
               else Long_Long_Integer (Interpres.Doubles.To_Uint32 (To_Bits (Arg_Number (2)))));
         begin
            New_Array (0, A);
            R := Obj (A);
            if Lim = 0 then
               return;
            end if;
            if Arg (1).Kind in Undefined | Empty then
               Push (A, Str (S));
               return;
            end if;
            declare
               Sep : constant Unit_Array := Units (Arg_String (1));
               P   : Natural := 0;
            begin
               if Sep'Length = 0 then
                  for K in U'Range loop
                     exit when Long_Long_Integer (H.Objects (A).Length) >= Lim;
                     Push (A, New_Units ([1 => U (K)]));
                  end loop;
                  return;
               end if;
               loop
                  declare
                     Q : constant Integer := Index_In (U, Sep, P);
                  begin
                     exit when Q < 0;
                     Push (A, Str_Slice (S, P, Q));
                     if Long_Long_Integer (H.Objects (A).Length) >= Lim then
                        return;
                     end if;
                     P := Q + Sep'Length;
                  end;
               end loop;
               Push (A, Str_Slice (S, P, U'Length));
            end;
         end;
      when N_Str_Repeat =>
         declare
            S : constant String_Id := This_String;
            N : constant Long_Float := Arg_Number (1);
         begin
            if N < 0.0 or else N = To_LF (Interpres.Doubles.Infinity) then
               Throw_Range ("Invalid count value: " & Number_Text (To_Bits (N)));
               return;
            end if;
            declare
               Count : constant Long_Long_Integer := To_Integer (N);
               Acc   : String_Id := A_Empty;
            begin
               if Count * Long_Long_Integer (Length (H.all, S)) > 100_000_000 then
                  Throw_Range ("Invalid string length");
                  return;
               end if;
               for K in 1 .. Count loop
                  Concat (H.all, Acc, S, Acc);
               end loop;
               R := Str (Acc);
            end;
         end;
      when N_Str_Pad_Start | N_Str_Pad_End =>
         declare
            S      : constant String_Id := This_String;
            U      : constant Unit_Array := Units (S);
            Target : constant Long_Long_Integer := Arg_Integer (1);
            Fill   : constant Unit_Array :=
              (if Arg (2).Kind in Undefined | Empty then Unit_String (" ") else Units (Arg_String (2)));
         begin
            if Target <= Long_Long_Integer (U'Length) or else Fill'Length = 0 then
               R := Str (S);
               return;
            end if;
            if Target > 100_000_000 then
               Throw_Range ("Invalid string length");
               return;
            end if;
            declare
               Need : constant Natural := Natural (Target) - U'Length;
               Pad  : Unit_Array (1 .. Need);
            begin
               for K in Pad'Range loop
                  Pad (K) := Fill ((K - 1) mod Fill'Length + Fill'First);
               end loop;
               R := New_Units ((if Id = N_Str_Pad_Start then Pad & U else U & Pad));
            end;
         end;
      when N_Str_Concat =>
         declare
            Acc : String_Id := This_String;
         begin
            for K in 1 .. Argc loop
               Concat (H.all, Acc, Arg_String (K), Acc);
            end loop;
            R := Str (Acc);
         end;
      when N_Str_To_String =>
         R := Str (This_String);
      when N_Str_Replace | N_Str_Replace_All =>
         declare
            S    : constant String_Id := This_String;
            U    : constant Unit_Array := Units (S);
            Pat  : constant Unit_Array := Units (Arg_String (1));
            Fn   : constant Boolean := Is_Callable (Arg (2));
            Rep  : constant Unit_Array := (if Fn then Nothing else Units (Arg_String (2)));
            Acc  : String_Id := A_Empty;
            P    : Natural := 0;
         begin
            loop
               declare
                  Q : constant Integer := Index_In (U, Pat, P);
                  Piece : String_Id;
               begin
                  exit when Q < 0 or else (Q > U'Length);
                  Concat (H.all, Acc, Sid (Str_Slice (S, P, Q)), Acc);
                  if Fn then
                     declare
                        V : Value;
                     begin
                        Call_Value (Arg (2), Undefined_Value, [New_Units (Pat), Int_Value (Long_Long_Integer (Q)),
                          Str (S)], V);
                        exit when Pending;
                        To_String (V, Piece);
                     end;
                  else
                     --  $& is the match, $$ a dollar; others as written.
                     declare
                        Buf : Unit_Array (1 .. Rep'Length * (Pat'Length + 1) + 1);
                        N   : Natural := 0;
                        K   : Natural := Rep'First;
                     begin
                        while K <= Rep'Last loop
                           if Rep (K) = Character'Pos ('$') and then K < Rep'Last
                             and then Rep (K + 1) = Character'Pos ('&')
                           then
                              Buf (N + 1 .. N + Pat'Length) := Pat;
                              N := N + Pat'Length;
                              K := K + 2;
                           elsif Rep (K) = Character'Pos ('$') and then K < Rep'Last
                             and then Rep (K + 1) = Character'Pos ('$')
                           then
                              N := N + 1;
                              Buf (N) := Rep (K);
                              K := K + 2;
                           else
                              N := N + 1;
                              Buf (N) := Rep (K);
                              K := K + 1;
                           end if;
                        end loop;
                        Make_String (H.all, Buf (1 .. N), Piece);
                     end;
                  end if;
                  Concat (H.all, Acc, Piece, Acc);
                  P := Q + Pat'Length;
                  if Pat'Length = 0 then
                     if Q < U'Length then
                        Concat (H.all, Acc, Sid (Str_Slice (S, Q, Q + 1)), Acc);
                     end if;
                     P := Q + 1;
                     exit when Id = N_Str_Replace or else P > U'Length;
                  end if;
                  exit when Id = N_Str_Replace;
               end;
            end loop;
            if P <= U'Length then
               Concat (H.all, Acc, Sid (Str_Slice (S, P, U'Length)), Acc);
            end if;
            R := Str (Acc);
         end;
      when N_Str_Locale_Compare =>
         declare
            A : constant String_Id := This_String;
            B : constant String_Id := Arg_String (1);
         begin
            R := Int_Value ((if Same_String (H.all, A, B) then 0 elsif Less_String (H.all, A, B) then -1 else 1));
         end;
      when N_Str_Normalize =>
         R := Str (This_String);

      ----------------------------------------------------------------- Number
      when N_BigInt =>
         --  BigInt (v) (21.2.1.1): not a constructor.
         if Construct then
            Throw_Type ("BigInt is not a constructor");
            return;
         end if;
         declare
            P : Value;
         begin
            To_Primitive_Hint (Arg (1), Hint_Number, P);
            if Pending then
               return;
            end if;
            case P.Kind is
               when Number_Value =>
                  if LF (P) /= Long_Float'Floor (LF (P)) or else abs LF (P) > Long_Float'Last then
                     Throw_Range ("The number " & To_UTF8 (H.all, Number_String (P.P))
                                  & " cannot be converted to a BigInt because it is not an integer");
                     return;
                  end if;
                  R := New_Big (Interpres.Bignum.From_Double (LF (P)));
               when BigInt_Value =>
                  R := P;
               when Boolean_Value =>
                  R := New_Big (Interpres.Bignum.Make (Long_Long_Integer (P.P)));
               when String_Value =>
                  declare
                     Ok : Boolean;
                     B  : constant Interpres.Bignum.Big := Interpres.Bignum.Parse (Units (Sid (P)), Ok);
                  begin
                     if not Ok then
                        Throw_Value (Make_Error (Syntax_Error_Proto, "Cannot convert " & To_UTF8 (H.all, Sid (P))
                                                 & " to a BigInt"));
                        return;
                     end if;
                     R := New_Big (B);
                  end;
               when Symbol_Value =>
                  Throw_Type ("Cannot convert a Symbol value to a bigint");
               when others =>
                  Throw_Type ("Cannot convert " & (if P.Kind = Null_Kind then "null" else "undefined")
                              & " to a BigInt");
            end case;
         end;
      when N_BigInt_As_Int_N | N_BigInt_As_Uint_N =>
         declare
            N : Value;
            B : constant Value := Arg (2);
         begin
            To_Number (Arg (1), N);
            if Pending then
               return;
            end if;
            if LF (N) /= LF (N) then
               N := Int_Value (0);
            end if;
            if LF (N) < 0.0 or else LF (N) > 2.0**53 - 1.0 then
               Throw_Range ("Invalid value: not (convertible to) a safe integer");
               return;
            end if;
            if B.Kind /= BigInt_Value then
               Throw_Type ("Cannot convert " & To_UTF8 (H.all, Arg_String (2)) & " to a BigInt");
               return;
            end if;
            declare
               Bits : constant Natural := Natural (Long_Float'Min (Long_Float'Truncation (LF (N)), 2.0**30));
            begin
               R := New_Big ((if Id = N_BigInt_As_Int_N then Interpres.Bignum.As_Int_N (Bits, Big_Of (B))
                              else Interpres.Bignum.As_Uint_N (Bits, Big_Of (B))));
            end;
         end;
      when N_BigInt_To_String | N_BigInt_Value_Of | N_BigInt_To_Locale_String =>
         declare
            V : constant Value :=
              (if This.Kind = Object_Value and then H.Objects (Oid (This)).Class = BigInt_Object
               then H.Objects (Oid (This)).This_Value else This);
            Radix : Long_Float := 10.0;
         begin
            if V.Kind /= BigInt_Value then
               Throw_Type ("BigInt.prototype." & (case Id is when N_BigInt_To_String => "toString",
                                                           when N_BigInt_Value_Of => "valueOf",
                                                           when others => "toLocaleString")
                           & " requires that 'this' be a BigInt");
               return;
            end if;
            if Id = N_BigInt_Value_Of then
               R := V;
               return;
            end if;
            if Id = N_BigInt_To_String and then Arg (1).Kind /= Undefined then
               declare
                  N : Value;
               begin
                  To_Number (Arg (1), N);
                  Radix := Long_Float'Truncation (LF (N));
               end;
               if Radix /= Radix or else Radix < 2.0 or else Radix > 36.0 then
                  Throw_Range ("toString() radix must be between 2 and 36");
                  return;
               end if;
            end if;
            declare
               T : constant String := Interpres.Bignum.Image (Big_Of (V), Positive (Radix));
            begin
               if Id = N_BigInt_To_Locale_String then
                  --  en-US: groups of three.
                  declare
                     Neg : constant Boolean := T (T'First) = '-';
                     D   : constant String := (if Neg then T (T'First + 1 .. T'Last) else T);
                     Buf : String (1 .. D'Length * 2 + 1);
                     N   : Natural := 0;
                  begin
                     if Neg then
                        N := 1;
                        Buf (1) := '-';
                     end if;
                     for K in D'Range loop
                        if K > D'First and then (D'Last - K + 1) mod 3 = 0 then
                           N := N + 1;
                           Buf (N) := ',';
                        end if;
                        N := N + 1;
                        Buf (N) := D (K);
                     end loop;
                     R := New_String (Buf (1 .. N));
                  end;
               else
                  R := New_String (T);
               end if;
            end;
         end;
      when N_Number =>
         declare
            V : Value := Int_Value (0);
         begin
            if Argc > 0 then
               --  Number (v) (21.1.1.1): a BigInt converts.
               declare
                  P : Value;
               begin
                  To_Numeric (Arg (1), P);
                  if P.Kind = BigInt_Value then
                     V := Num (Interpres.Bignum.To_Double (Big_Of (P)));
                  elsif not Pending then
                     V := P;
                  end if;
               end;
            end if;
            if Construct then
               declare
                  O : Object_Id;
               begin
                  New_Object (H.all, Number_Object, Number_Proto, O);
                  H.Objects (O).This_Value := V;
                  R := Obj (O);
               end;
            else
               R := V;
            end if;
         end;
      when N_Number_Is_Integer | N_Number_Is_Safe_Integer =>
         R := Bool (Arg (1).Kind = Number_Value and then Interpres.Doubles.Is_Finite (Arg (1).P)
                    and then LF (Arg (1)) = Long_Float'Truncation (LF (Arg (1)))
                    and then (Id = N_Number_Is_Integer or else abs LF (Arg (1)) <= 2.0**53 - 1.0));
      when N_Number_Is_Finite =>
         R := Bool (Arg (1).Kind = Number_Value and then Interpres.Doubles.Is_Finite (Arg (1).P));
      when N_Number_Is_NaN =>
         R := Bool (Arg (1).Kind = Number_Value and then Interpres.Doubles.Is_NaN (Arg (1).P));
      when N_Num_To_String =>
         declare
            X     : constant Long_Float := This_Number;
            Radix : constant Long_Long_Integer := Arg_Integer (1, 10);
         begin
            if Pending then
               return;
            end if;
            if Radix < 2 or else Radix > 36 then
               Throw_Range ("toString() radix must be between 2 and 36");
               return;
            end if;
            if Radix = 10 or else X /= X or else abs X = To_LF (Interpres.Doubles.Infinity) then
               R := Str (Number_String (To_Bits (X)));
            else
               R := New_Units (Radix_String (X, Positive (Radix)));
            end if;
         end;
      when N_Num_To_Fixed =>
         declare
            X : constant Long_Float := This_Number;
            D : constant Long_Long_Integer := Arg_Integer (1);
         begin
            if Pending then
               return;
            end if;
            if D < 0 or else D > 100 then
               Throw_Range ("toFixed() digits argument must be between 0 and 100");
               return;
            end if;
            R := New_Units (Fixed (X, Natural (D)));
         end;
      when N_Num_Value_Of =>
         R := Num (This_Number);
      when N_Boolean =>
         if Construct then
            declare
               O : Object_Id;
            begin
               New_Object (H.all, Boolean_Object, Boolean_Proto, O);
               H.Objects (O).This_Value := Bool (To_Boolean (Arg (1)));
               R := Obj (O);
            end;
         else
            R := Bool (To_Boolean (Arg (1)));
         end if;
      when N_Bool_To_String | N_Bool_Value_Of =>
         declare
            B : Value := This;
         begin
            if B.Kind = Object_Value and then H.Objects (Oid (B)).Class = Boolean_Object then
               B := H.Objects (Oid (B)).This_Value;
            end if;
            if B.Kind /= Boolean_Value then
               Throw_Type ("Boolean.prototype method called on a non-boolean");
               return;
            end if;
            R := (if Id = N_Bool_Value_Of then B else Str ((if B.P /= 0 then A_True else A_False)));
         end;
      when N_Parse_Int =>
         R := Parse_Int (Units (Arg_String (1)), Arg_Integer (2));
      when N_Parse_Float =>
         R := Parse_Float (Units (Arg_String (1)));
      when N_Is_NaN =>
         R := Bool (Arg_Number (1) /= Arg_Number (1));
      when N_Is_Finite =>
         R := Bool (Interpres.Doubles.Is_Finite (To_Bits (Arg_Number (1))));

      ------------------------------------------------------------------- Math
      when N_Math_Abs | N_Math_Floor | N_Math_Ceil | N_Math_Round | N_Math_Trunc | N_Math_Sign | N_Math_Sqrt
         | N_Math_Cbrt | N_Math_Sin | N_Math_Cos | N_Math_Tan | N_Math_Asin | N_Math_Acos | N_Math_Atan
         | N_Math_Exp | N_Math_Log | N_Math_Log2 | N_Math_Log10 | N_Math_Fround | N_Math_Sinh | N_Math_Cosh
         | N_Math_Tanh | N_Math_Log1p | N_Math_Expm1 =>
         declare
            X : constant Value := (if Arg (1).Kind = Number_Value then Arg (1) else Num (Arg_Number (1)));
         begin
            if Id = N_Math_Abs then
               R := (Number_Value, Interpres.Doubles.Absolute (X.P));
            elsif Id in N_Math_Floor | N_Math_Ceil | N_Math_Trunc | N_Math_Round and then LF (X) = 0.0 then
               R := X;   --  keeps -0
            else
               R := Num (Math_1 (Id, LF (X)));
            end if;
         end;
      when N_Math_Pow =>
         R := (Number_Value, Interpres.Doubles.Power (To_Bits (Arg_Number (1)), To_Bits (Arg_Number (2))));
      when N_Math_Min | N_Math_Max =>
         declare
            Acc : Long_Float := (if Id = N_Math_Min then To_LF (Interpres.Doubles.Infinity)
                                 else To_LF (Interpres.Doubles.Negative_Infinity));
            Is_NaN : Boolean := False;
         begin
            for K in 1 .. Argc loop
               declare
                  X : constant Long_Float := Arg_Number (K);
               begin
                  if X /= X then
                     Is_NaN := True;
                  elsif Id = N_Math_Min then
                     if X < Acc or else (X = 0.0 and then Acc = 0.0
                       and then Interpres.Doubles.Is_Negative (To_Bits (X)))
                     then
                        Acc := X;
                     end if;
                  else
                     if X > Acc or else (X = 0.0 and then Acc = 0.0
                       and then not Interpres.Doubles.Is_Negative (To_Bits (X)))
                     then
                        Acc := X;
                     end if;
                  end if;
               end;
            end loop;
            R := (if Is_NaN then NaN_Value else Num (Acc));
         end;
      when N_Math_Atan2 =>
         declare
            Y : constant Long_Float := Arg_Number (1);
            X : constant Long_Float := Arg_Number (2);
         begin
            if X /= X or else Y /= Y then
               R := NaN_Value;
            elsif X = 0.0 and then Y = 0.0 then
               R := Num ((if Interpres.Doubles.Is_Negative (To_Bits (X)) then
                            (if Interpres.Doubles.Is_Negative (To_Bits (Y)) then -Ada.Numerics.Pi else Ada.Numerics.Pi)
                          else Y));
            else
               R := Num (Arctan (Y, X));
            end if;
         end;
      when N_Math_Random =>
         R := Num (Random);
      when N_Math_Hypot =>
         declare
            Acc : Long_Float := 0.0;
         begin
            for K in 1 .. Argc loop
               Acc := Acc + Arg_Number (K) ** 2;
            end loop;
            R := Num (Sqrt (Acc));
         end;
      when N_Math_Imul =>
         declare
            A : constant Unsigned_32 := Interpres.Doubles.To_Uint32 (To_Bits (Arg_Number (1)));
            B : constant Unsigned_32 := Interpres.Doubles.To_Uint32 (To_Bits (Arg_Number (2)));
            P : constant Unsigned_32 := A * B;
         begin
            R := Num ((if P >= 2**31 then Long_Float (P) - 2.0**32 else Long_Float (P)));
         end;
      when N_Math_Clz32 =>
         declare
            X : Unsigned_32 := Interpres.Doubles.To_Uint32 (To_Bits (Arg_Number (1)));
            N : Natural := 0;
         begin
            if X = 0 then
               N := 32;
            else
               while (X and 16#8000_0000#) = 0 loop
                  N := N + 1;
                  X := Shift_Left (X, 1);
               end loop;
            end if;
            R := Int_Value (Long_Long_Integer (N));
         end;

      ----------------------------------------------------------------- Errors
      when N_Error .. N_URI_Error =>
         Make_Native_Error ((case Id is
                               when N_Type_Error => Type_Error_Proto,
                               when N_Range_Error => Range_Error_Proto,
                               when N_Reference_Error => Reference_Error_Proto,
                               when N_Syntax_Error => Syntax_Error_Proto,
                               when N_Eval_Error => Eval_Error_Proto,
                               when N_URI_Error => URI_Error_Proto,
                               when others => Error_Proto));
         Install_Cause (Arg (2));
      when N_Aggregate_Error =>
         --  AggregateError (errors, message, options).
         declare
            O    : Object_Id;
            List : Object_Id;
            It   : Object_Id;
            V    : Value;
            Done : Boolean;
         begin
            New_Object (H.all, Error_Object, Proto_For (Aggregate_Error_Proto), O);
            if Arg (2).Kind not in Undefined | Empty then
               Put (O, A_Message, Str (Arg_String (2)), Enumerable => False);
            end if;
            R := Obj (O);
            Install_Cause (Arg (3));
            New_Array (0, List);
            Make_Iterator (Arg (1), It);
            if Pending then
               return;
            end if;
            loop
               Iterator_Step (It, V, Done);
               exit when Done or else Pending;
               Push (List, V);
            end loop;
            Put (O, Atom_Of ("errors"), Obj (List), Enumerable => False);
            Put (O, Atom_Of ("stack"), New_Units (Error_Label (O) & Unit_String (ASCII.LF & "    at <anonymous>")),
                 Enumerable => False);
         end;
      when N_Encode_URI => Encode_URI (True);
      when N_Encode_URI_Component => Encode_URI (False);
      when N_Decode_URI => Decode_URI (True);
      when N_Decode_URI_Component => Decode_URI (False);
      when N_Read_File =>
         --  The host's read-only file access: a file's text (UTF-8), or a
         --  number saying why it cannot be read. Nothing here writes or runs.
         R := Null_Value;
         if Arg (1).Kind = String_Value then
            declare
               Max_Bytes : constant := 8 * 2**20;
               T : Text_Access := Read_File (To_UTF8 (H.all, Sid (Arg (1))));
               procedure Free is new Ada.Unchecked_Deallocation (Text, Text_Access);
            begin
               if T /= null then
                  if T'Length > Max_Bytes then
                     Throw_Range ("File too large to read (over 8 MiB)");
                  else
                     declare
                        S : String (1 .. T'Length);
                     begin
                        for K in T'Range loop
                           S (K - T'First + 1) := Character'Val (T (K));
                        end loop;
                        R := New_String (S);
                     end;
                  end if;
                  Free (T);
               else
                  --  Why not: 1 missing, 2 a directory, 3 anything else.
                  declare
                     use Ada.Directories;
                     P : constant String := To_UTF8 (H.all, Sid (Arg (1)));
                  begin
                     R := Int_Value ((if not Exists (P) then 1 elsif Kind (P) = Directory then 2 else 3));
                  exception
                     when others => R := Int_Value (3);
                  end;
               end if;
            end;
         end if;
      when N_Error_To_String =>
         if This.Kind /= Object_Value then
            Throw_Type ("Error.prototype.toString called on non-object");
            return;
         end if;
         declare
            N, M   : Value;
            SN, SM : String_Id;
         begin
            Get (This, A_Name, N);
            Get (This, A_Message, M);
            if N.Kind = Undefined then
               SN := Atom_Of ("Error");
            else
               To_String (N, SN);
            end if;
            if M.Kind = Undefined then
               SM := A_Empty;
            else
               To_String (M, SM);
            end if;
            if Length (H.all, SN) = 0 then
               R := Str (SM);
            elsif Length (H.all, SM) = 0 then
               R := Str (SN);
            else
               R := New_Units (Units (SN) & Unit_String (": ") & Units (SM));
            end if;
         end;

      ------------------------------------------------------------------- JSON
      when N_JSON_Stringify =>
         declare
            Gap  : constant Unit_Array :=
              (if Arg (3).Kind = Number_Value then Spaces (Natural (Long_Long_Integer'Max (0,
                Long_Long_Integer'Min (10, To_Integer (LF (Arg (3)))))))
               elsif Arg (3).Kind = String_Value then
                 (declare U : constant Unit_Array := Units (Sid (Arg (3)));
                  begin U (U'First .. U'First + Natural'Min (10, U'Length) - 1))
               else Nothing);
            P      : Units_Access;
            Skip   : Boolean;
            Change : constant Value := (if Is_Callable (Arg (2)) then Arg (2) else Undefined_Value);
            Holder : Value := Undefined_Value;
            Only   : Object_Id := 0;
         begin
            JSON_Depth := 0;
            if Change.Kind = Object_Value then
               declare
                  O : Object_Id;
               begin
                  New_Object (H.all, Ordinary, Object_Proto, O);
                  Put (O, A_Empty, Arg (1));
                  Holder := Obj (O);
               end;
            elsif Arg (2).Kind = Object_Value and then H.Objects (Oid (Arg (2))).Class = Array_Object then
               New_Array (0, Only);
               for K in 0 .. H.Objects (Oid (Arg (2))).Length - 1 loop
                  declare
                     E   : constant Value := Get_Index (Oid (Arg (2)), K);
                     A   : Atom;
                     Old : Boolean := False;
                  begin
                     exit when Pending;
                     if E.Kind in String_Value | Number_Value
                       or else (E.Kind = Object_Value
                                and then H.Objects (Oid (E)).Class in String_Object | Number_Object)
                     then
                        To_Key (E, A);
                        for J in 0 .. H.Objects (Only).Length - 1 loop
                           Old := Old or else Sid (Element (H.all, Only, J)) = A;
                        end loop;
                        if not Old then
                           Push (Only, Str (A));
                        end if;
                     end if;
                  end;
               end loop;
            end if;
            if Pending then
               return;
            end if;
            Stringify (Arg (1), Holder, A_Empty, -1, Change, Only, Gap, Nothing, P, Skip);
            R := (if Skip or else Pending then Undefined_Value else New_Units (P.all));
            Free (P);
         end;
      when N_JSON_Parse =>
         JSON_Parse (Units (Arg_String (1)), R);

      --------------------------------------------------------------- Timers
      when N_Date .. N_Zone_Offset =>
         Date_Native (Id, This, First, Argc, Construct, R);
      when N_RegExp .. N_Str_Search =>
         Regexp_Native (Id, This, First, Argc, Construct, R);
      when N_Date_Now =>
         R := Num (Long_Float'Floor (Time_Ms + Virtual_Now));
      when N_Performance_Now =>
         declare
            use Ada.Real_Time;
            T : constant Duration := To_Duration (Clock - Started);
         begin
            R := Num (Long_Float (T) * 1000.0 + Virtual_Now);
         end;
   end case;
end Call_Native;
