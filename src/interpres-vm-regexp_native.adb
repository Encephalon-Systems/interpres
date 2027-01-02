--  RegExp (22.2.4 - 22.2.6) and the String methods that take one.
separate (Interpres.VM)
procedure Regexp_Native
  (Id0 : Native_Id; This0 : Value; First : Natural; Argc : Natural; Construct : Boolean; R : out Value)
is
   use Interpres.Regex;

   Nothing : constant Unit_Array (1 .. 0) := [others => 0];

   function Raw_Arg (K : Positive) return Value is
     (if K <= Argc then Stack (First + K - 1) else Undefined_Value);

   --  RegExp.prototype [Symbol.match] and the rest are the String methods
   --  with the receiver and the first argument the other way round.
   Swapped : constant Boolean := Id0 in N_RegExp_Sym_Match .. N_RegExp_Sym_Split;
   Id      : constant Native_Id :=
     (case Id0 is
         when N_RegExp_Sym_Match => N_Str_Match,
         when N_RegExp_Sym_Match_All => N_Str_Match_All,
         when N_RegExp_Sym_Replace => N_Str_Replace,
         when N_RegExp_Sym_Search => N_Str_Search,
         when N_RegExp_Sym_Split => N_Str_Split,
         when others => Id0);
   This    : constant Value := (if Swapped then Raw_Arg (1) else This0);

   function Arg (K : Positive) return Value is
     (if K = 1 and then Swapped then This0 else Raw_Arg (K));

   function Is_RegExp (V : Value) return Boolean is
     (V.Kind = Object_Value and then H.Objects (Oid (V)).Class = RegExp_Object);

   function Prog (O : Object_Id) return Pattern_Access is (Regexes (H.Objects (O).Code));

   function Slice (S : String_Id; From, To : Natural) return String_Id is
      Out_S : String_Id;
   begin
      if To <= From then
         return A_Empty;
      end if;
      Substring (H.all, S, From + 1, To, Out_S);
      return Out_S;
   end Slice;

   function To_Str (V : Value) return String_Id is
      S : String_Id;
   begin
      To_String (V, S);
      return S;
   end To_Str;

   function Last_Index (O : Object_Id) return Natural is
      V, N : Value;
   begin
      Get (Obj (O), A_Last_Index, V);
      if Pending then
         return 0;
      end if;
      To_Number (V, N);
      declare
         X : constant Long_Float := LF (N);
      begin
         return (if X /= X or else X <= 0.0 then 0 elsif X > 2.0E9 then Natural'Last / 2
                 else Natural (Long_Float'Truncation (X)));
      end;
   end Last_Index;

   procedure Set_Last_Index (O : Object_Id; N : Natural) is
   begin
      Set (Obj (O), A_Last_Index, Int_Value (Long_Long_Integer (N)), True);
   end Set_Last_Index;

   --  AdvanceStringIndex (22.2.7.3).
   function Advance (S : String_Id; I : Natural; Unicode : Boolean) return Natural is
      L : constant Natural := Length (H.all, S);
   begin
      if not Unicode or else I + 1 >= L then
         return I + 1;
      end if;
      if Unit (H.all, S, I + 1) in 16#D800# .. 16#DBFF# and then Unit (H.all, S, I + 2) in 16#DC00# .. 16#DFFF# then
         return I + 2;
      end if;
      return I + 1;
   end Advance;

   --  RegExpBuiltinExec (22.2.7.2): the match array, or null.
   --  For test (Only_Test) a match is just True: no array is made.
   procedure Exec (O : Object_Id; S : String_Id; Res : out Value; Only_Test : Boolean := False) is
      P  : constant Pattern_Access := Prog (O);
      F  : constant Flag_Set := Flags_Of (P.all);
      GY : constant Boolean := F.Global or else F.Sticky;
      SL : constant Natural := Length (H.all, S);
      LI : Natural := Last_Index (O);
      Caps : Capture_Array (0 .. 2 * Groups (P.all) + 1);
      Found, Too_Long : Boolean;
   begin
      Res := Null_Value;
      if Pending then
         return;
      end if;
      if not GY then
         LI := 0;
      end if;
      if LI > SL then
         if GY then
            Set_Last_Index (O, 0);
         end if;
         return;
      end if;
      --  The units themselves, not a copy: a match runs no script.
      Match (P.all, H.Units (H.Strings (S).First .. H.Strings (S).First + SL - 1), LI, F.Sticky, Caps, Found, Too_Long);
      if Too_Long then
         Throw_Range ("Maximum call stack size exceeded (regular expression backtracking)");
         return;
      end if;
      if not Found then
         if GY then
            Set_Last_Index (O, 0);
         end if;
         return;
      end if;
      if GY then
         Set_Last_Index (O, Caps (1));
         if Pending then
            return;
         end if;
      end if;
      if Only_Test then
         Res := True_Value;
         return;
      end if;
      declare
         A      : Object_Id;
         G      : Value := Undefined_Value;
         Named  : constant Boolean := Has_Names (P.all);
      begin
         New_Array (0, A);
         for K in 0 .. Groups (P.all) loop
            Push (A, (if Caps (2 * K) >= 0 then Str (Slice (S, Caps (2 * K), Caps (2 * K + 1))) else Undefined_Value));
         end loop;
         Put (A, Atom_Of ("index"), Int_Value (Long_Long_Integer (Caps (0))));
         Put (A, Atom_Of ("input"), Str (S));
         if Named then
            declare
               GO : Object_Id;
               A2 : Atom;
               SN : String_Id;
            begin
               New_Object (H.all, Ordinary, 0, GO);
               for K in 1 .. Groups (P.all) loop
                  if Group_Name (P.all, K)'Length > 0 then
                     Make_String (H.all, Group_Name (P.all, K), SN);
                     Intern (H.all, SN, A2);
                     Put (GO, A2, Element (H.all, A, K));
                  end if;
               end loop;
               G := Obj (GO);
            end;
         end if;
         Put (A, Atom_Of ("groups"), G);
         if F.Has_Indices then
            declare
               IA : Object_Id;
               Pair : Object_Id;
            begin
               New_Array (0, IA);
               for K in 0 .. Groups (P.all) loop
                  if Caps (2 * K) >= 0 then
                     New_Array (0, Pair);
                     Push (Pair, Int_Value (Long_Long_Integer (Caps (2 * K))));
                     Push (Pair, Int_Value (Long_Long_Integer (Caps (2 * K + 1))));
                     Push (IA, Obj (Pair));
                  else
                     Push (IA, Undefined_Value);
                  end if;
               end loop;
               Put (IA, Atom_Of ("groups"), Undefined_Value);
               Put (A, Atom_Of ("indices"), Obj (IA));
            end;
         end if;
         Res := Obj (A);
      end;
   end Exec;

   function Flag_Text (F : Flag_Set) return String is
     ((if F.Has_Indices then "d" else "") & (if F.Global then "g" else "") & (if F.Ignore_Case then "i" else "")
      & (if F.Multiline then "m" else "") & (if F.Dot_All then "s" else "") & (if F.Unicode then "u" else "")
      & (if F.Unicode_Sets then "v" else "") & (if F.Sticky then "y" else ""));

   --  EscapeRegExpPattern (22.2.6.13.1).
   function Source_Text (O : Object_Id) return Unit_Array is
      S : constant Unit_Array := Units (Sid (H.Objects (O).This_Value));
      Out_U : Unit_Array (1 .. 2 * S'Length + 4);
      N : Natural := 0;
      In_Class : Boolean := False;
      K : Natural := S'First;
   begin
      if S'Length = 0 then
         return [Character'Pos ('('), Character'Pos ('?'), Character'Pos (':'), Character'Pos (')')];
      end if;
      while K <= S'Last loop
         declare
            C : constant Code_Unit := S (K);
         begin
            if C = 92 and then K < S'Last then
               N := N + 2;
               Out_U (N - 1 .. N) := S (K .. K + 1);
               K := K + 2;
            else
               if C = 91 then
                  In_Class := True;
               elsif C = 93 then
                  In_Class := False;
               end if;
               if C = 47 and then not In_Class then
                  N := N + 2;
                  Out_U (N - 1 .. N) := [92, 47];
               elsif C = 10 then
                  N := N + 2;
                  Out_U (N - 1 .. N) := [92, 110];
               elsif C = 13 then
                  N := N + 2;
                  Out_U (N - 1 .. N) := [92, 114];
               else
                  N := N + 1;
                  Out_U (N) := C;
               end if;
               K := K + 1;
            end if;
         end;
      end loop;
      return Out_U (1 .. N);
   end Source_Text;

   --  GetSubstitution (22.1.3.19.1).
   function Substitution (Matched : String_Id; S : String_Id; Position : Natural; Caps : Object_Id;
                          Groups_V : Value; Rep : Unit_Array) return Unit_Array
   is
      M    : constant Unit_Array := Units (Matched);
      SL   : constant Natural := Length (H.all, S);
      NCap : constant Natural := (if Caps = 0 then 0 else H.Objects (Caps).Length);
      Tail_At : constant Natural := Natural'Min (SL, Position + M'Length);
      Buf  : Unit_Array (1 .. Rep'Length * 2 + 16);
      Len  : Natural := 0;
      type Units_Ptr is access Unit_Array;
      Acc  : Units_Ptr := new Unit_Array'(Nothing);
      K    : Natural := Rep'First;
      procedure Free is new Ada.Unchecked_Deallocation (Unit_Array, Units_Ptr);

      procedure Flush is
         Old : Units_Ptr := Acc;
      begin
         if Len > 0 then
            Acc := new Unit_Array'(Old.all & Buf (1 .. Len));
            Free (Old);
            Len := 0;
         end if;
      end Flush;

      procedure Add (U : Unit_Array) is
         Old : Units_Ptr;
      begin
         Flush;
         Old := Acc;
         Acc := new Unit_Array'(Old.all & U);
         Free (Old);
      end Add;

      procedure One (C : Code_Unit) is
      begin
         if Len = Buf'Length then
            Flush;
         end if;
         Len := Len + 1;
         Buf (Len) := C;
      end One;

      --  S's units From .. To - 1, from 0 (a getter of Groups_V may have
      --  moved them since the last time).
      function Part (From, To : Natural) return Unit_Array is
        (H.Units (H.Strings (S).First + From .. H.Strings (S).First + To - 1));

      function Cap_Units (N : Positive) return Unit_Array is
         V : constant Value := Element (H.all, Caps, N - 1);
      begin
         return (if V.Kind = String_Value then Units (Sid (V)) else Nothing);
      end Cap_Units;
   begin
      while K <= Rep'Last loop
         if Rep (K) = 36 and then K < Rep'Last then
            declare
               C : constant Code_Unit := Rep (K + 1);
            begin
               if C = 36 then
                  One (36);
                  K := K + 2;
               elsif C = 38 then
                  Add (M);
                  K := K + 2;
               elsif C = 96 then
                  Add (Part (0, Position));
                  K := K + 2;
               elsif C = 39 then
                  Add (Part (Tail_At, SL));
                  K := K + 2;
               elsif C in 48 .. 57 then
                  declare
                     D1 : constant Natural := Natural (C - 48);
                     D2 : constant Integer :=
                       (if K + 2 <= Rep'Last and then Rep (K + 2) in 48 .. 57 then Integer (Rep (K + 2) - 48) else -1);
                  begin
                     if D2 >= 0 and then D1 * 10 + D2 in 1 .. NCap then
                        Add (Cap_Units (D1 * 10 + D2));
                        K := K + 3;
                     elsif D1 in 1 .. NCap then
                        Add (Cap_Units (D1));
                        K := K + 2;
                     else
                        One (36);
                        K := K + 1;
                     end if;
                  end;
               elsif C = 60 and then Groups_V.Kind = Object_Value then
                  declare
                     J : Natural := K + 2;
                  begin
                     while J <= Rep'Last and then Rep (J) /= 62 loop
                        J := J + 1;
                     end loop;
                     if J > Rep'Last then
                        One (36);
                        K := K + 1;
                     else
                        declare
                           NS : String_Id;
                           A  : Atom;
                           V  : Value;
                        begin
                           Make_String (H.all, Rep (K + 2 .. J - 1), NS);
                           Intern (H.all, NS, A);
                           Get (Groups_V, A, V);
                           if V.Kind /= Undefined then
                              Add (Units (To_Str (V)));
                           end if;
                           K := J + 1;
                        end;
                     end if;
                  end;
               else
                  One (36);
                  K := K + 1;
               end if;
            end;
         else
            One (Rep (K));
            K := K + 1;
         end if;
      end loop;
      Flush;
      return R : constant Unit_Array := Acc.all do
         Free (Acc);
      end return;
   end Substitution;

   --  A RegExp made from Arg (1) the way match, matchAll and search do.
   function Coerce (V : Value; Flags : String) return Object_Id is
      NR  : Value;
      Src : String_Id;
      FS  : String_Id;
   begin
      if Is_RegExp (V) then
         return Oid (V);
      end if;
      Src := (if V.Kind = Undefined then A_Empty else To_Str (V));
      Make_String (H.all, Flags, FS);
      if Pending then
         return 0;
      end if;
      New_RegExp (Src, FS, RegExp_Proto, NR);
      return (if NR.Kind = Object_Value then Oid (NR) else 0);
   end Coerce;

   function This_Str return String_Id is
   begin
      if This.Kind in Undefined | Null_Kind then
         Throw_Type ("String.prototype method called on null or undefined");
         return A_Empty;
      end if;
      return To_Str (This);
   end This_Str;

   --  Every match of a global O over S (lastIndex from 0), as exec results.
   procedure All_Matches (O : Object_Id; S : String_Id; List : out Object_Id) is
      Uni : constant Boolean := Flags_Of (Prog (O).all).Unicode or else Flags_Of (Prog (O).all).Unicode_Sets;
      M   : Value;
   begin
      New_Array (0, List);
      Set_Last_Index (O, 0);
      loop
         exit when Pending;
         Exec (O, S, M);
         exit when M.Kind /= Object_Value or else Pending;
         Push (List, M);
         exit when not Flags_Of (Prog (O).all).Global;   --  a non-global one matches once
         if Length (H.all, Sid (Element (H.all, Oid (M), 0))) = 0 then
            Set_Last_Index (O, Advance (S, Last_Index (O), Uni));
         end if;
      end loop;
   end All_Matches;

   procedure Need_RegExp (Name : String; O : out Object_Id) is
   begin
      O := 0;
      if Is_RegExp (This) then
         O := Oid (This);
      else
         Throw_Type ("Method RegExp.prototype." & Name & " called on incompatible receiver");
      end if;
   end Need_RegExp;

   O : Object_Id;
begin
   R := Undefined_Value;
   if Swapped and then Id /= N_Str_Match_All and then not Is_RegExp (This0) then
      --  (The standard lets any object with exec and flags be one.)
      Throw_Type ("RegExp.prototype method called on an incompatible receiver");
      return;
   end if;
   case Id is
      when N_RegExp =>
         declare
            P  : constant Value := Arg (1);
            Fl : constant Value := Arg (2);
            Src, FS : String_Id;
         begin
            if not Construct and then Is_RegExp (P) and then Fl.Kind = Undefined then
               R := P;
               return;
            end if;
            if Is_RegExp (P) then
               Src := Sid (H.Objects (Oid (P)).This_Value);
               if Fl.Kind = Undefined then
                  Make_String (H.all, Flag_Text (Flags_Of (Prog (Oid (P)).all)), FS);
               else
                  FS := To_Str (Fl);
               end if;
            else
               Src := (if P.Kind = Undefined then A_Empty else To_Str (P));
               FS := (if Fl.Kind = Undefined then A_Empty else To_Str (Fl));
            end if;
            if Pending then
               return;
            end if;
            New_RegExp (Src, FS, (if Construct then Proto_Of_Target (RegExp_Proto) else RegExp_Proto), R);
         end;
      when N_RegExp_Exec | N_RegExp_Test =>
         Need_RegExp ((if Id = N_RegExp_Exec then "exec" else "test"), O);
         if O = 0 then
            return;
         end if;
         declare
            S : constant String_Id := To_Str (Arg (1));
            M : Value;
         begin
            if Pending then
               return;
            end if;
            Exec (O, S, M, Only_Test => Id = N_RegExp_Test);
            R := (if Id = N_RegExp_Exec then M else Bool (M.Kind = True_Value.Kind));
         end;
      when N_RegExp_To_String =>
         if This.Kind /= Object_Value then
            Throw_Type ("RegExp.prototype.toString called on incompatible receiver");
            return;
         end if;
         if Is_RegExp (This) then
            R := New_Units ([47] & Source_Text (Oid (This)) & [47]
                            & Units (New_String_Id (Flag_Text (Flags_Of (Prog (Oid (This)).all)))));
         else
            declare
               SV, FV : Value;
            begin
               Get (This, Atom_Of ("source"), SV);
               Get (This, Atom_Of ("flags"), FV);
               R := New_Units ([47] & Units (To_Str (SV)) & [47] & Units (To_Str (FV)));
            end;
         end if;
      when N_RegExp_Source | N_RegExp_Flags | N_RegExp_Global .. N_RegExp_Unicode_Sets =>
         if This.Kind = Object_Value and then Oid (This) = RegExp_Proto then
            R := (case Id is
                     when N_RegExp_Source => New_String ("(?:)"),
                     when N_RegExp_Flags => New_String (""),
                     when others => Undefined_Value);
            return;
         end if;
         if not Is_RegExp (This) then
            if Id = N_RegExp_Flags and then This.Kind = Object_Value then
               R := New_String ("");
               return;
            end if;
            Throw_Type ("RegExp.prototype getter called on non-RegExp object");
            return;
         end if;
         declare
            F : constant Flag_Set := Flags_Of (Prog (Oid (This)).all);
         begin
            R := (case Id is
                     when N_RegExp_Source => New_Units (Source_Text (Oid (This))),
                     when N_RegExp_Flags => New_String (Flag_Text (F)),
                     when N_RegExp_Global => Bool (F.Global),
                     when N_RegExp_Ignore_Case => Bool (F.Ignore_Case),
                     when N_RegExp_Multiline => Bool (F.Multiline),
                     when N_RegExp_Dot_All => Bool (F.Dot_All),
                     when N_RegExp_Unicode => Bool (F.Unicode),
                     when N_RegExp_Sticky => Bool (F.Sticky),
                     when N_RegExp_Has_Indices => Bool (F.Has_Indices),
                     when others => Bool (F.Unicode_Sets));
         end;
      when N_Str_Match =>
         declare
            S : constant String_Id := This_Str;
         begin
            if Pending then
               return;
            end if;
            O := Coerce (Arg (1), "");
            if O = 0 then
               return;
            end if;
            if not Flags_Of (Prog (O).all).Global then
               Exec (O, S, R);
               return;
            end if;
            declare
               List, Out_A : Object_Id;
            begin
               All_Matches (O, S, List);
               if Pending then
                  return;
               end if;
               if H.Objects (List).Length = 0 then
                  R := Null_Value;
                  return;
               end if;
               New_Array (0, Out_A);
               for K in 0 .. H.Objects (List).Length - 1 loop
                  Push (Out_A, Element (H.all, Oid (Element (H.all, List, K)), 0));
               end loop;
               R := Obj (Out_A);
            end;
         end;
      when N_Str_Match_All =>
         declare
            S : constant String_Id := This_Str;
            List : Object_Id;
            It   : Object_Id;
         begin
            if Pending then
               return;
            end if;
            if not Swapped and then Is_RegExp (Arg (1))
              and then not Flags_Of (Prog (Oid (Arg (1))).all).Global
            then
               Throw_Type ("String.prototype.matchAll called with a non-global RegExp argument");
               return;
            end if;
            if Is_RegExp (Arg (1)) then
               --  A copy, so the argument's lastIndex is left alone.
               declare
                  FS : String_Id;
                  C  : Value;
               begin
                  Make_String (H.all, Flag_Text (Flags_Of (Prog (Oid (Arg (1))).all)), FS);
                  New_RegExp (Sid (H.Objects (Oid (Arg (1))).This_Value), FS, RegExp_Proto, C);
                  O := Oid (C);
               end;
            else
               O := Coerce (Arg (1), "g");
            end if;
            if O = 0 or else Pending then
               return;
            end if;
            All_Matches (O, S, List);
            Make_Iterator (Obj (List), It);
            R := Obj (It);
         end;
      when N_Str_Search =>
         declare
            S : constant String_Id := This_Str;
            Caps : Capture_Array (0 .. 1);
            Found, Too_Long : Boolean;
         begin
            if Pending then
               return;
            end if;
            O := Coerce (Arg (1), "");
            if O = 0 then
               return;
            end if;
            declare
               P    : constant Pattern_Access := Prog (O);
               All_Caps : Capture_Array (0 .. 2 * Groups (P.all) + 1);
            begin
               Match (P.all, Units (S), 0, Flags_Of (P.all).Sticky, All_Caps, Found, Too_Long);
               Caps := All_Caps (0 .. 1);
            end;
            R := Int_Value ((if Found then Long_Long_Integer (Caps (0)) else -1));
         end;
      when N_Str_Replace | N_Str_Replace_All =>
         declare
            S    : constant String_Id := This_Str;
            Fn   : constant Boolean := Is_Callable (Arg (2));
            Rep  : String_Id := A_Empty;
            List : Object_Id;
            Acc  : String_Id := A_Empty;
            Next : Natural := 0;
         begin
            O := Oid (Arg (1));
            if Id = N_Str_Replace_All and then not Flags_Of (Prog (O).all).Global then
               Throw_Type ("replaceAll must be called with a global RegExp");
               return;
            end if;
            if not Fn then
               Rep := To_Str (Arg (2));
            end if;
            if Pending then
               return;
            end if;
            if Flags_Of (Prog (O).all).Global then
               All_Matches (O, S, List);
            else
               New_Array (0, List);
               declare
                  M : Value;
               begin
                  Exec (O, S, M);
                  if M.Kind = Object_Value then
                     Push (List, M);
                  end if;
               end;
            end if;
            if Pending then
               return;
            end if;
            for K in 0 .. H.Objects (List).Length - 1 loop
               declare
                  M        : constant Object_Id := Oid (Element (H.all, List, K));
                  Matched  : constant String_Id := Sid (Element (H.all, M, 0));
                  IV       : Value;
                  GV       : Value;
                  Position : Natural;
                  Caps     : Object_Id;
                  Piece    : String_Id;
               begin
                  Get (Obj (M), Atom_Of ("index"), IV);
                  Get (Obj (M), Atom_Of ("groups"), GV);
                  Position := Natural (LF (IV));
                  New_Array (0, Caps);
                  for J in 1 .. H.Objects (M).Length - 1 loop
                     Push (Caps, Element (H.all, M, J));
                  end loop;
                  if Fn then
                     declare
                        NArgs : constant Natural :=
                          H.Objects (Caps).Length + 3 + (if GV.Kind = Object_Value then 1 else 0);
                        Args  : Value_Array (1 .. NArgs);
                        V     : Value;
                     begin
                        Args (1) := Str (Matched);
                        for J in 1 .. H.Objects (Caps).Length loop
                           Args (J + 1) := Element (H.all, Caps, J - 1);
                        end loop;
                        Args (H.Objects (Caps).Length + 2) := Int_Value (Long_Long_Integer (Position));
                        Args (H.Objects (Caps).Length + 3) := Str (S);
                        if GV.Kind = Object_Value then
                           Args (NArgs) := GV;
                        end if;
                        Call_Value (Arg (2), Undefined_Value, Args, V);
                        if Pending then
                           return;
                        end if;
                        Piece := To_Str (V);
                     end;
                  else
                     Make_String (H.all, Substitution (Matched, S, Position, Caps, GV, Units (Rep)), Piece);
                  end if;
                  if Pending then
                     return;
                  end if;
                  if Position >= Next then
                     Concat (H.all, Acc, Slice (S, Next, Position), Acc);
                     Concat (H.all, Acc, Piece, Acc);
                     Next := Position + Length (H.all, Matched);
                  end if;
               end;
            end loop;
            Concat (H.all, Acc, Slice (S, Next, Length (H.all, S)), Acc);
            R := Str (Acc);
         end;
      when N_Str_Split =>
         declare
            S    : constant String_Id := This_Str;
            U    : constant Unit_Array := Units (S);
            Size : constant Natural := U'Length;
            A    : Object_Id;
            Lim  : Long_Long_Integer := 2**32 - 1;
            P    : constant Pattern_Access := Prog (Oid (Arg (1)));
            Uni  : constant Boolean := Flags_Of (P.all).Unicode or else Flags_Of (P.all).Unicode_Sets;
            Caps : Capture_Array (0 .. 2 * Groups (P.all) + 1);
            Found, Too_Long : Boolean;
            Pp, Q : Natural := 0;
         begin
            if Pending then
               return;
            end if;
            if Arg (2).Kind /= Undefined then
               declare
                  N : Value;
               begin
                  To_Number (Arg (2), N);
                  Lim := Long_Long_Integer (Interpres.Doubles.To_Uint32 (N.P));
               end;
            end if;
            New_Array (0, A);
            R := Obj (A);
            if Lim = 0 then
               return;
            end if;
            if Size = 0 then
               Match (P.all, U, 0, True, Caps, Found, Too_Long);
               if not Found then
                  Push (A, Str (S));
               end if;
               return;
            end if;
            while Q < Size loop
               Match (P.all, U, Q, True, Caps, Found, Too_Long);
               if Too_Long then
                  Throw_Range ("Maximum call stack size exceeded (regular expression backtracking)");
                  return;
               end if;
               if not Found then
                  Q := Advance (S, Q, Uni);
               else
                  declare
                     E : constant Natural := Natural'Min (Caps (1), Size);
                  begin
                     if E = Pp then
                        Q := Advance (S, Q, Uni);
                     else
                        Push (A, Str (Slice (S, Pp, Q)));
                        if Long_Long_Integer (H.Objects (A).Length) = Lim then
                           return;
                        end if;
                        for K in 1 .. Groups (P.all) loop
                           Push (A, (if Caps (2 * K) >= 0 then Str (Slice (S, Caps (2 * K), Caps (2 * K + 1)))
                                     else Undefined_Value));
                           if Long_Long_Integer (H.Objects (A).Length) = Lim then
                              return;
                           end if;
                        end loop;
                        Pp := E;
                        Q := Pp;
                     end if;
                  end;
               end if;
            end loop;
            Push (A, Str (Slice (S, Pp, Size)));
         end;
      when others =>
         null;
   end case;
end Regexp_Native;
