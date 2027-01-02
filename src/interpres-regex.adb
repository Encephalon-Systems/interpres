with Ada.Unchecked_Deallocation;
with Ada.Wide_Characters.Handling;

package body Interpres.Regex is

   Max_Code : constant := 200_000;
   Infinite : constant := -1;

   function Is_Line_Terminator (C : Natural) return Boolean is
     (C = 10 or else C = 13 or else C = 16#2028# or else C = 16#2029#);

   function Is_Word (C : Natural) return Boolean is
     (C in 48 .. 57 | 65 .. 90 | 97 .. 122 | 95);

   Space_Ranges : constant Range_Array :=
     [(9, 13), (32, 32), (160, 160), (16#1680#, 16#1680#), (16#2000#, 16#200A#), (16#2028#, 16#2029#),
      (16#202F#, 16#202F#), (16#205F#, 16#205F#), (16#3000#, 16#3000#), (16#FEFF#, 16#FEFF#)];
   Digit_Ranges : constant Range_Array := [1 => (48, 57)];
   Word_Ranges  : constant Range_Array := [(48, 57), (65, 90), (95, 95), (97, 122)];

   --  Canonicalize (22.2.2.7.3), near enough: upper case (non-Unicode
   --  mode keeps ASCII from mapping out of it), lower case with u.
   function Canon (C : Natural; Unicode : Boolean) return Natural is
      use Ada.Wide_Characters.Handling;
   begin
      if C > 16#FFFF# then
         return C;
      end if;
      if C < 128 then
         return (if C in 97 .. 122 then C - 32 else C);
      end if;
      declare
         W : constant Wide_Character := Wide_Character'Val (C);
         U : constant Natural := Wide_Character'Pos ((if Unicode then To_Lower (To_Upper (W)) else To_Upper (W)));
      begin
         if not Unicode and then U < 128 then
            return C;
         end if;
         return (if Unicode then Wide_Character'Pos (To_Upper (Wide_Character'Val (U))) else U);
      end;
   end Canon;

   procedure Parse_Flags (S : Unit_Array; F : out Flag_Set; Ok : out Boolean) is
      procedure Set (B : in out Boolean) is
      begin
         if B then
            Ok := False;
         end if;
         B := True;
      end Set;
   begin
      F := (others => False);
      Ok := True;
      for C of S loop
         case C is
            when 103 => Set (F.Global);        --  g
            when 105 => Set (F.Ignore_Case);   --  i
            when 109 => Set (F.Multiline);     --  m
            when 115 => Set (F.Dot_All);       --  s
            when 117 => Set (F.Unicode);       --  u
            when 121 => Set (F.Sticky);        --  y
            when 100 => Set (F.Has_Indices);   --  d
            when 118 => Set (F.Unicode_Sets);  --  v
            when others => Ok := False;
         end case;
      end loop;
      if F.Unicode and then F.Unicode_Sets then
         Ok := False;
      end if;
   end Parse_Flags;

   function Groups (P : Pattern) return Natural is (P.Group_Len);

   function Flags_Of (P : Pattern) return Flag_Set is (P.Flags);

   function Group_Name (P : Pattern; K : Positive) return Unit_Array is
     (if K <= P.Group_Len then P.Names_Text (P.Names (K).First .. P.Names (K).Last) else [1 .. 0 => 0]);

   function Has_Names (P : Pattern) return Boolean is
   begin
      for N of P.Names loop
         if N.Last >= N.First then
            return True;
         end if;
      end loop;
      return False;
   end Has_Names;

   ------------------------------------------------------------------ compile

   procedure Compile (Source : Unit_Array; F : Flag_Set; P : out Pattern_Access; Message : out String;
                      Last : out Natural)
   is
      U : constant Boolean := F.Unicode or else F.Unicode_Sets;

      --  The tree.
      type Node_Kind is (R_Empty, R_Char, R_Any, R_Class, R_Seq, R_Alt, R_Group, R_Look, R_Back, R_Named_Back,
                         R_Bol, R_Eol, R_Word_B, R_Not_Word_B, R_Repeat);
      type Node is record
         Kind      : Node_Kind := R_Empty;
         A, B      : Integer := 0;        --  char, class, group, kind; repeat min and max
         Greedy    : Boolean := True;
         Child     : Natural := 0;
         Next      : Natural := 0;
         Cap_Lo    : Natural := 1;        --  groups inside (Cap_Lo > Cap_Hi: none)
         Cap_Hi    : Natural := 0;
      end record;
      Max_Nodes : constant Natural := 4 * Source'Length + 16;
      type Node_Array is array (1 .. Max_Nodes) of Node;
      type Node_Access is access Node_Array;
      Nodes : Node_Access := new Node_Array;
      N_Count : Natural := 0;

      Max_Ranges : constant Natural := 16 * Source'Length + 64;
      type Range_Store is array (1 .. Max_Ranges) of Char_Range;
      type Range_Access is access Range_Store;
      Ranges  : Range_Access := new Range_Store;
      R_Count : Natural := 0;
      Max_Classes : constant Natural := Source'Length + 8;
      type Class_Store is array (1 .. Max_Classes) of Class_Rec;
      Classes : Class_Store;
      C_Count : Natural := 0;

      Max_Groups : constant Natural := Source'Length / 2 + 1;
      type Group_Names is array (1 .. Max_Groups) of Name_Rec;
      Names   : Group_Names := [others => (1, 0)];
      Names_Text : Unit_Array (1 .. Source'Length);
      NT_Count : Natural := 0;
      G_Count : Natural := 0;

      Pos    : Positive := Source'First;
      Failed : Boolean := False;
      Regs   : Natural := 0;

      procedure Fail (M : String) is
      begin
         if not Failed then
            Failed := True;
            Last := Natural'Min (M'Length, Message'Length);
            Message (Message'First .. Message'First + Last - 1) := M (M'First .. M'First + Last - 1);
         end if;
      end Fail;

      function New_Node (K : Node_Kind; A : Integer := 0; B : Integer := 0) return Natural is
      begin
         if N_Count = Max_Nodes then
            Fail ("Regular expression too large");
            return 1;
         end if;
         N_Count := N_Count + 1;
         Nodes (N_Count) := (Kind => K, A => A, B => B, others => <>);
         return N_Count;
      end New_Node;

      function At_End return Boolean is (Pos > Source'Last);
      function Peek return Natural is (if At_End then 0 else Natural (Source (Pos)));
      function Peek_At (K : Natural) return Natural is
        (if Pos + K > Source'Last then 0 else Natural (Source (Pos + K)));

      --  The next character (a whole code point with u).
      function Take return Natural is
         C : constant Natural := Natural (Source (Pos));
      begin
         Pos := Pos + 1;
         if U and then C in 16#D800# .. 16#DBFF# and then not At_End and then Peek in 16#DC00# .. 16#DFFF# then
            declare
               L : constant Natural := Peek;
            begin
               Pos := Pos + 1;
               return 16#10000# + (C - 16#D800#) * 1024 + (L - 16#DC00#);
            end;
         end if;
         return C;
      end Take;

      procedure Add_Range (Lo, Hi : Natural) is
      begin
         if R_Count = Max_Ranges then
            Fail ("Regular expression too large");
            return;
         end if;
         R_Count := R_Count + 1;
         Ranges (R_Count) := (Lo, Hi);
      end Add_Range;

      --  The complement of the sorted, disjoint ranges T.
      procedure Add_Complement (T : Range_Array) is
         Next : Natural := 0;
      begin
         for R of T loop
            if R.Lo > Next then
               Add_Range (Next, R.Lo - 1);
            end if;
            Next := R.Hi + 1;
         end loop;
         if Next <= 16#10FFFF# then
            Add_Range (Next, 16#10FFFF#);
         end if;
      end Add_Complement;

      procedure Add_Set (T : Range_Array; Negate : Boolean) is
      begin
         if Negate then
            Add_Complement (T);
         else
            for R of T loop
               Add_Range (R.Lo, R.Hi);
            end loop;
         end if;
      end Add_Set;

      function Class_Node (First : Natural; Negated : Boolean) return Natural is
      begin
         if C_Count = Max_Classes then
            Fail ("Regular expression too large");
            return 1;
         end if;
         C_Count := C_Count + 1;
         Classes (C_Count) := (First => First, Last => R_Count, Negated => Negated);
         return New_Node (R_Class, C_Count);
      end Class_Node;

      function Hex (C : Natural) return Integer is
        (if C in 48 .. 57 then C - 48 elsif C in 65 .. 70 then C - 55 elsif C in 97 .. 102 then C - 87 else -1);

      --  N hex digits, or -1 (Pos unmoved).
      function Hex_Digits (N : Positive) return Integer is
         V : Integer := 0;
      begin
         for K in 0 .. N - 1 loop
            if Hex (Peek_At (K)) < 0 then
               return -1;
            end if;
            V := V * 16 + Hex (Peek_At (K));
         end loop;
         Pos := Pos + N;
         return V;
      end Hex_Digits;

      --  \u: four digits, a surrogate pair of them (u), or {…} (u).
      function Unicode_Escape return Integer is
      begin
         if U and then Peek = 123 then   --  {
            declare
               V : Integer := 0;
               Save : constant Positive := Pos;
            begin
               Pos := Pos + 1;
               if Hex (Peek) < 0 then
                  Pos := Save;
                  return -1;
               end if;
               while not At_End and then Hex (Peek) >= 0 loop
                  V := V * 16 + Hex (Peek);
                  if V > 16#10FFFF# then
                     Fail ("Invalid Unicode escape");
                     return -1;
                  end if;
                  Pos := Pos + 1;
               end loop;
               if Peek /= 125 then
                  Pos := Save;
                  return -1;
               end if;
               Pos := Pos + 1;
               return V;
            end;
         end if;
         declare
            V : constant Integer := Hex_Digits (4);
         begin
            if U and then V in 16#D800# .. 16#DBFF# and then Peek = 92 and then Peek_At (1) = 117 then
               declare
                  Save : constant Positive := Pos;
                  L    : Integer;
               begin
                  Pos := Pos + 2;
                  L := Hex_Digits (4);
                  if L in 16#DC00# .. 16#DFFF# then
                     return 16#10000# + (V - 16#D800#) * 1024 + (L - 16#DC00#);
                  end if;
                  Pos := Save;
               end;
            end if;
            return V;
         end;
      end Unicode_Escape;

      --  A character escape after \ (Pos at the letter); -1 when it is a
      --  class escape or something else the caller handles.
      function Char_Escape (In_Class : Boolean) return Integer is
         C : constant Natural := Peek;
      begin
         case C is
            when 116 => Pos := Pos + 1; return 9;     --  t
            when 110 => Pos := Pos + 1; return 10;    --  n
            when 118 => Pos := Pos + 1; return 11;    --  v
            when 102 => Pos := Pos + 1; return 12;    --  f
            when 114 => Pos := Pos + 1; return 13;    --  r
            when 98 =>                                 --  b: backspace in a class
               if In_Class then
                  Pos := Pos + 1;
                  return 8;
               end if;
               return -1;
            when 48 =>                                 --  \0
               if Peek_At (1) not in 48 .. 57 then
                  Pos := Pos + 1;
                  return 0;
               end if;
               if U then
                  Fail ("Invalid decimal escape");
                  return -1;
               end if;
               declare
                  V : Natural := 0;
                  K : Natural := 0;
               begin
                  while K < 3 and then Peek in 48 .. 55 and then V * 8 + (Peek - 48) <= 255 loop
                     V := V * 8 + (Peek - 48);
                     Pos := Pos + 1;
                     K := K + 1;
                  end loop;
                  return V;
               end;
            when 99 =>                                 --  c
               if Peek_At (1) in 65 .. 90 | 97 .. 122 then
                  declare
                     L : constant Natural := Peek_At (1);
                  begin
                     Pos := Pos + 2;
                     return L mod 32;
                  end;
               end if;
               if U then
                  Fail ("Invalid unicode escape");
                  return -1;
               end if;
               return 92;   --  the backslash itself, then c
            when 120 =>                                --  x
               Pos := Pos + 1;
               declare
                  V : constant Integer := Hex_Digits (2);
               begin
                  if V >= 0 then
                     return V;
                  end if;
                  if U then
                     Fail ("Invalid escape");
                  end if;
                  return 120;
               end;
            when 117 =>                                --  u
               Pos := Pos + 1;
               declare
                  V : constant Integer := Unicode_Escape;
               begin
                  if V >= 0 then
                     return V;
                  end if;
                  if U then
                     Fail ("Invalid Unicode escape");
                  end if;
                  return 117;
               end;
            when 100 | 68 | 119 | 87 | 115 | 83 =>     --  d D w W s S: classes
               return -1;
            when 49 .. 57 =>
               return -1;
            when others =>
               if U and then not (C in 94 | 36 | 92 | 46 | 42 | 43 | 63 | 40 | 41 | 91 | 93 | 123 | 125 | 124 | 47
                                  or else (In_Class and then C = 45))
               then
                  Fail ("Invalid escape");
                  return -1;
               end if;
               return Take;
         end case;
      end Char_Escape;

      --  \d and friends: the set, into the ranges.
      function Class_Escape (C : Natural; Negate : Boolean := False) return Boolean is
      begin
         case C is
            when 100 => Add_Set (Digit_Ranges, Negate);
            when 68  => Add_Set (Digit_Ranges, not Negate);
            when 119 => Add_Set (Word_Ranges, Negate);
            when 87  => Add_Set (Word_Ranges, not Negate);
            when 115 => Add_Set (Space_Ranges, Negate);
            when 83  => Add_Set (Space_Ranges, not Negate);
            when others => return False;
         end case;
         return True;
      end Class_Escape;

      function Parse_Class return Natural is
         First   : constant Natural := R_Count + 1;
         Negated : Boolean := False;
      begin
         Pos := Pos + 1;   --  [
         if Peek = 94 then
            Negated := True;
            Pos := Pos + 1;
         end if;
         loop
            if At_End then
               Fail ("Unterminated character class");
               return 1;
            end if;
            exit when Peek = 93;
            declare
               Lo      : Integer;
               Is_Set  : Boolean := False;
            begin
               if Peek = 92 then
                  Pos := Pos + 1;
                  if At_End then
                     Fail ("\ at end of pattern");
                     return 1;
                  end if;
                  if Class_Escape (Peek) then
                     Pos := Pos + 1;
                     Is_Set := True;
                     Lo := -1;
                  else
                     Lo := Char_Escape (True);
                     if Lo < 0 and then not Failed then
                        --  \1 and the like in a class: a literal (Annex B).
                        Lo := Take;
                     end if;
                  end if;
               else
                  Lo := Take;
               end if;
               exit when Failed;
               if Peek = 45 and then Peek_At (1) /= 93 and then Peek_At (1) /= 0 then   --  a range
                  Pos := Pos + 1;
                  declare
                     Hi     : Integer;
                     Hi_Set : Boolean := False;
                  begin
                     if Peek = 92 then
                        Pos := Pos + 1;
                        if Class_Escape (Peek) then
                           Pos := Pos + 1;
                           Hi_Set := True;
                           Hi := -1;
                        else
                           Hi := Char_Escape (True);
                           if Hi < 0 and then not Failed then
                              Hi := Take;
                           end if;
                        end if;
                     else
                        Hi := Take;
                     end if;
                     exit when Failed;
                     if Is_Set or else Hi_Set then
                        if U then
                           Fail ("Invalid character class");
                           return 1;
                        end if;
                        if not Is_Set then
                           Add_Range (Lo, Lo);
                        end if;
                        Add_Range (45, 45);
                        if not Hi_Set then
                           Add_Range (Hi, Hi);
                        end if;
                     elsif Lo > Hi then
                        Fail ("Range out of order in character class");
                        return 1;
                     else
                        Add_Range (Lo, Hi);
                     end if;
                  end;
               elsif not Is_Set then
                  Add_Range (Lo, Lo);
               end if;
            end;
         end loop;
         Pos := Pos + 1;   --  ]
         return Class_Node (First, Negated);
      end Parse_Class;

      function Parse_Disjunction return Natural;

      --  {n}, {n,}, {n,m} at Pos: Ok and the bounds, or not a quantifier.
      procedure Braces (Min, Max : out Integer; Ok : out Boolean) is
         Save : constant Positive := Pos;

         function Number return Integer is
            V : Long_Long_Integer := 0;
         begin
            if Peek not in 48 .. 57 then
               return -1;
            end if;
            while Peek in 48 .. 57 loop
               V := Long_Long_Integer'Min (V * 10 + Long_Long_Integer (Peek - 48), 2**31 - 1);
               Pos := Pos + 1;
            end loop;
            return Integer (V);
         end Number;
      begin
         Ok := False;
         Min := 0;
         Max := 0;
         Pos := Pos + 1;
         Min := Number;
         if Min < 0 then
            Pos := Save;
            return;
         end if;
         if Peek = 44 then
            Pos := Pos + 1;
            if Peek = 125 then
               Max := Infinite;
            else
               Max := Number;
               if Max < 0 then
                  Pos := Save;
                  return;
               end if;
            end if;
         else
            Max := Min;
         end if;
         if Peek /= 125 then
            Pos := Save;
            return;
         end if;
         Pos := Pos + 1;
         Ok := True;
      end Braces;

      function Group_Name_At return Name_Rec is
         First : constant Natural := NT_Count + 1;
      begin
         while not At_End and then Peek /= 62 loop
            NT_Count := NT_Count + 1;
            Names_Text (NT_Count) := Source (Pos);
            Pos := Pos + 1;
         end loop;
         if At_End or else NT_Count < First then
            Fail ("Invalid capture group name");
         else
            Pos := Pos + 1;   --  >
         end if;
         return (First, NT_Count);
      end Group_Name_At;

      function Parse_Term return Natural is
         Atom      : Natural := 0;
         Cap_Start : constant Natural := G_Count + 1;
         Quantifiable : Boolean := True;
         C : constant Natural := Peek;
      begin
         case C is
            when 94 =>
               Pos := Pos + 1;
               return New_Node (R_Bol);
            when 36 =>
               Pos := Pos + 1;
               return New_Node (R_Eol);
            when 46 =>
               Pos := Pos + 1;
               Atom := New_Node (R_Any);
            when 91 =>
               Atom := Parse_Class;
            when 40 =>
               Pos := Pos + 1;
               if Peek = 63 then   --  (?
                  case Peek_At (1) is
                     when 58 =>   --  (?:
                        Pos := Pos + 2;
                        Atom := New_Node (R_Group, 0);
                        Nodes (Atom).Child := Parse_Disjunction;
                     when 61 | 33 =>   --  (?= (?!
                        declare
                           K : constant Integer := (if Peek_At (1) = 61 then 0 else 1);
                        begin
                           Pos := Pos + 2;
                           Atom := New_Node (R_Look, K);
                           Nodes (Atom).Child := Parse_Disjunction;
                           Quantifiable := not U;
                        end;
                     when 60 =>   --  (?<
                        if Peek_At (2) in 61 | 33 then
                           declare
                              K : constant Integer := (if Peek_At (2) = 61 then 2 else 3);
                           begin
                              Pos := Pos + 3;
                              Atom := New_Node (R_Look, K);
                              Nodes (Atom).Child := Parse_Disjunction;
                              Quantifiable := False;
                           end;
                        else
                           Pos := Pos + 2;
                           G_Count := G_Count + 1;
                           declare
                              G : constant Natural := G_Count;
                           begin
                              if G <= Max_Groups then
                                 Names (G) := Group_Name_At;
                              end if;
                              Atom := New_Node (R_Group, G);
                              Nodes (Atom).Child := Parse_Disjunction;
                           end;
                        end if;
                     when others =>
                        Fail ("Invalid group");
                        return 1;
                  end case;
               else
                  G_Count := G_Count + 1;
                  declare
                     G : constant Natural := G_Count;
                  begin
                     Atom := New_Node (R_Group, G);
                     Nodes (Atom).Child := Parse_Disjunction;
                  end;
               end if;
               if Peek /= 41 then
                  Fail ("Unterminated group");
                  return 1;
               end if;
               Pos := Pos + 1;
            when 41 =>
               Fail ("Unmatched ')'");
               return 1;
            when 42 | 43 | 63 =>
               Fail ("Nothing to repeat");
               return 1;
            when 123 =>
               declare
                  Mn, Mx : Integer;
                  Ok     : Boolean;
                  Save   : constant Positive := Pos;
               begin
                  Braces (Mn, Mx, Ok);
                  if Ok or else U then
                     Fail ("Nothing to repeat");
                     return 1;
                  end if;
                  Pos := Save + 1;
                  Atom := New_Node (R_Char, 123);
               end;
            when 93 | 125 =>
               if U then
                  Fail ("Lone quantifier brackets");
                  return 1;
               end if;
               Pos := Pos + 1;
               Atom := New_Node (R_Char, C);
            when 92 =>
               Pos := Pos + 1;
               if At_End then
                  Fail ("\ at end of pattern");
                  return 1;
               end if;
               case Peek is
                  when 98 =>
                     Pos := Pos + 1;
                     return New_Node (R_Word_B);
                  when 66 =>
                     Pos := Pos + 1;
                     return New_Node (R_Not_Word_B);
                  when 100 | 68 | 119 | 87 | 115 | 83 =>
                     declare
                        First : constant Natural := R_Count + 1;
                        Ignored : constant Boolean := Class_Escape (Peek);
                        pragma Unreferenced (Ignored);
                     begin
                        Pos := Pos + 1;
                        Atom := Class_Node (First, False);
                     end;
                  when 49 .. 57 =>
                     declare
                        V    : Natural := 0;
                        Save : constant Positive := Pos;
                     begin
                        while Peek in 48 .. 57 loop
                           V := Natural'Min (V * 10 + (Peek - 48), 100_000);
                           Pos := Pos + 1;
                        end loop;
                        Atom := New_Node (R_Back, V);
                        Nodes (Atom).B := Save;   --  to reread as an octal escape (Annex B)
                     end;
                  when 107 =>   --  \k<name>
                     if Peek_At (1) = 60 then
                        Pos := Pos + 2;
                        declare
                           N : constant Name_Rec := Group_Name_At;
                        begin
                           Atom := New_Node (R_Named_Back, N.First, N.Last);
                        end;
                     elsif U then
                        Fail ("Invalid named reference");
                        return 1;
                     else
                        Pos := Pos + 1;
                        Atom := New_Node (R_Char, 107);
                     end if;
                  when others =>
                     declare
                        V : constant Integer := Char_Escape (False);
                     begin
                        if Failed then
                           return 1;
                        end if;
                        if V < 0 then
                           Atom := New_Node (R_Char, Take);
                        else
                           Atom := New_Node (R_Char, V);
                        end if;
                     end;
               end case;
            when others =>
               Atom := New_Node (R_Char, Take);
         end case;
         if Failed then
            return 1;
         end if;
         Nodes (Atom).Cap_Lo := Cap_Start;
         Nodes (Atom).Cap_Hi := G_Count;
         --  A quantifier.
         declare
            Mn, Mx : Integer := -2;
            Ok     : Boolean := True;
         begin
            case Peek is
               when 42 => Mn := 0; Mx := Infinite; Pos := Pos + 1;
               when 43 => Mn := 1; Mx := Infinite; Pos := Pos + 1;
               when 63 => Mn := 0; Mx := 1; Pos := Pos + 1;
               when 123 =>
                  Braces (Mn, Mx, Ok);
                  if not Ok then
                     if U then
                        Fail ("Incomplete quantifier");
                        return 1;
                     end if;
                     Mn := -2;
                  end if;
               when others => null;
            end case;
            if Mn = -2 then
               return Atom;
            end if;
            if not Quantifiable then
               Fail ("Invalid quantifier");
               return 1;
            end if;
            if Mx /= Infinite and then Mx < Mn then
               Fail ("numbers out of order in {} quantifier");
               return 1;
            end if;
            declare
               Q : constant Natural := New_Node (R_Repeat, Mn, Mx);
            begin
               if Peek = 63 then
                  Nodes (Q).Greedy := False;
                  Pos := Pos + 1;
               end if;
               Nodes (Q).Child := Atom;
               Nodes (Q).Cap_Lo := Cap_Start;
               Nodes (Q).Cap_Hi := G_Count;
               return Q;
            end;
         end;
      end Parse_Term;

      function Parse_Alternative return Natural is
         S    : constant Natural := New_Node (R_Seq);
         Tail : Natural := 0;
      begin
         while not At_End and then Peek /= 124 and then Peek /= 41 and then not Failed loop
            declare
               T : constant Natural := Parse_Term;
            begin
               exit when Failed;
               if Tail = 0 then
                  Nodes (S).Child := T;
               else
                  Nodes (Tail).Next := T;
               end if;
               Tail := T;
            end;
         end loop;
         return S;
      end Parse_Alternative;

      Nesting : Natural := 0;       --  groups and lookarounds open here

      function Parse_Disjunction_In return Natural is
         First : constant Natural := Parse_Alternative;
      begin
         if Peek /= 124 or else Failed then
            return First;
         end if;
         declare
            A    : constant Natural := New_Node (R_Alt);
            Tail : Natural := First;
         begin
            Nodes (A).Child := First;
            while Peek = 124 and then not Failed loop
               Pos := Pos + 1;
               declare
                  Alt : constant Natural := Parse_Alternative;
               begin
                  Nodes (Tail).Next := Alt;
                  Tail := Alt;
               end;
            end loop;
            return A;
         end;
      end Parse_Disjunction_In;

      function Parse_Disjunction return Natural is
      begin
         if Nesting = 1_000 then
            Fail ("Regular expression too large");
            return 1;
         end if;
         Nesting := Nesting + 1;
         return N : constant Natural := Parse_Disjunction_In do
            Nesting := Nesting - 1;
         end return;
      end Parse_Disjunction;

      ----------------------------------------------------------------- code

      type Code_Store is array (1 .. Max_Code) of Instruction;
      pragma Suppress_Initialization (Code_Store);   --  Emit sets each one it gives
      type Code_Access is access Code_Store;
      Code   : Code_Access := new Code_Store;
      C_Len  : Natural := 0;

      procedure Emit (K : Op_Kind; A : Integer := 0; B : Integer := 0) is
      begin
         if C_Len = Max_Code then
            Fail ("Regular expression too large");
            return;
         end if;
         C_Len := C_Len + 1;
         Code (C_Len) := (K, A, B);
      end Emit;

      procedure Gen (N : Natural);

      procedure Gen_List (First : Natural) is
         K : Natural := First;
      begin
         while K /= 0 and then not Failed loop
            Gen (K);
            K := Nodes (K).Next;
         end loop;
      end Gen_List;

      --  One optional (or looping) copy of Body: a split, then the body.
      procedure Gen (N : Natural) is
         X : constant Node := Nodes (N);
      begin
         if Failed then
            return;
         end if;
         case X.Kind is
            when R_Empty => null;
            when R_Char =>
               Emit (I_Char, (if F.Ignore_Case then Canon (X.A, U) else X.A));
            when R_Any =>
               Emit ((if F.Dot_All then I_Any else I_Dot));
            when R_Class =>
               Emit (I_Class, X.A);
            when R_Seq =>
               Gen_List (X.Child);
            when R_Alt =>
               --  split L1, next; L1: alt; jump end; ...
               declare
                  K    : Natural := X.Child;
                  Jump : Natural := 0;       --  the last one; each has the one before it, until the end is known
               begin
                  while K /= 0 and then not Failed loop
                     if Nodes (K).Next /= 0 then
                        Emit (I_Split);
                        declare
                           S : constant Natural := C_Len;
                        begin
                           Code (S).A := C_Len + 1;
                           Gen (K);
                           Emit (I_Jump, Jump);
                           Jump := C_Len;
                           Code (S).B := C_Len + 1;
                        end;
                     else
                        Gen (K);
                     end if;
                     K := Nodes (K).Next;
                  end loop;
                  while Jump /= 0 and then not Failed loop
                     declare
                        Before : constant Natural := Code (Jump).A;
                     begin
                        Code (Jump).A := C_Len + 1;
                        Jump := Before;
                     end;
                  end loop;
               end;
            when R_Group =>
               if X.A > 0 then
                  Emit (I_Save, 2 * X.A);
                  Gen (X.Child);
                  Emit (I_Save, 2 * X.A + 1);
               else
                  Gen (X.Child);
               end if;
            when R_Look =>
               Emit (I_Look, X.A);
               declare
                  L : constant Natural := C_Len;
               begin
                  Gen (X.Child);
                  Emit (I_Match);
                  Code (L).B := C_Len + 1;
               end;
            when R_Back =>
               if X.A <= G_Count then
                  Emit (I_Back, X.A);
               elsif U then
                  Fail ("Invalid escape");
               else
                  --  Not a group: an octal escape, or the digits themselves (Annex B).
                  declare
                     K : Positive := X.B;
                     V : Natural := 0;
                     D : Natural := 0;
                  begin
                     if Source (K) in 48 .. 55 then
                        while K <= Source'Last and then D < 3 and then Source (K) in 48 .. 55
                          and then V * 8 + Natural (Source (K) - 48) <= 255
                        loop
                           V := V * 8 + Natural (Source (K) - 48);
                           K := K + 1;
                           D := D + 1;
                        end loop;
                        Emit (I_Char, V);
                     end if;
                     while K <= Source'Last and then Source (K) in 48 .. 57 loop
                        Emit (I_Char, Natural (Source (K)));
                        K := K + 1;
                     end loop;
                  end;
               end if;
            when R_Named_Back =>
               declare
                  Found : Natural := 0;
               begin
                  for G in 1 .. Natural'Min (G_Count, Max_Groups) loop
                     if Names_Text (Names (G).First .. Names (G).Last) = Names_Text (X.A .. X.B) then
                        Found := G;
                     end if;
                  end loop;
                  if Found = 0 then
                     Fail ("Invalid named capture referenced");
                  else
                     Emit (I_Back, Found);
                  end if;
               end;
            when R_Bol => Emit (I_Bol);
            when R_Eol => Emit (I_Eol);
            when R_Word_B => Emit (I_Word_B);
            when R_Not_Word_B => Emit (I_Not_Word_B);
            when R_Repeat =>
               declare
                  Mn  : constant Integer := X.A;
                  Mx  : constant Integer := X.B;
                  Lo  : constant Natural := X.Cap_Lo;
                  Hi  : constant Natural := X.Cap_Hi;
                  Reg : Natural;

                  procedure Iteration is
                  begin
                     if Lo <= Hi then
                        Emit (I_Reset, 2 * Lo, 2 * Hi + 1);
                     end if;
                     Gen (X.Child);
                  end Iteration;
               begin
                  if Mn > 10_000 or else (Mx /= Infinite and then Mx > 10_000) then
                     Fail ("Regular expression too large");
                     return;
                  end if;
                  for K in 1 .. Mn loop
                     Iteration;
                     exit when Failed;
                  end loop;
                  if Mx = Infinite then
                     Regs := Regs + 1;
                     Reg := Regs;
                     declare
                        Top : constant Natural := C_Len + 1;
                        S   : Natural;
                     begin
                        Emit (I_Split);
                        S := C_Len;
                        Emit (I_Mark, Reg);
                        Iteration;
                        Emit (I_Progress, Reg);
                        Emit (I_Jump, Top);
                        if X.Greedy then
                           Code (S).A := S + 1;
                           Code (S).B := C_Len + 1;
                        else
                           Code (S).A := C_Len + 1;
                           Code (S).B := S + 1;
                        end if;
                     end;
                  else
                     declare
                        Splits : array (1 .. Natural'Max (Mx - Mn, 0)) of Natural := [others => 0];
                     begin
                        for K in 1 .. Mx - Mn loop
                           Emit (I_Split);
                           Splits (K) := C_Len;
                           Iteration;
                           exit when Failed;
                        end loop;
                        for K in Splits'Range loop
                           if Splits (K) /= 0 then
                              if X.Greedy then
                                 Code (Splits (K)).A := Splits (K) + 1;
                                 Code (Splits (K)).B := C_Len + 1;
                              else
                                 Code (Splits (K)).A := C_Len + 1;
                                 Code (Splits (K)).B := Splits (K) + 1;
                              end if;
                           end if;
                        end loop;
                     end;
                  end if;
               end;
         end case;
      end Gen;

      Root : Natural;

      procedure Free is new Ada.Unchecked_Deallocation (Node_Array, Node_Access);
      procedure Free is new Ada.Unchecked_Deallocation (Range_Store, Range_Access);
      procedure Free is new Ada.Unchecked_Deallocation (Code_Store, Code_Access);

      --  The scratch tables, freed on every way out.
      procedure Release is
      begin
         Free (Nodes);
         Free (Ranges);
         Free (Code);
      end Release;
   begin
      P := null;
      Message := [others => ' '];
      Last := 0;
      if Source'Length = 0 then
         Root := New_Node (R_Empty);
      else
         Root := Parse_Disjunction;
         if not Failed and then not At_End then
            Fail ((if Peek = 41 then "Unmatched ')'" else "Invalid regular expression"));
         end if;
      end if;
      if Failed then
         Release;
         return;
      end if;
      if G_Count > Max_Groups then
         Fail ("Too many capture groups");
         Release;
         return;
      end if;
      --  Duplicate names are an error.
      for A in 1 .. G_Count loop
         for B in A + 1 .. G_Count loop
            if Names (A).Last >= Names (A).First
              and then Names_Text (Names (A).First .. Names (A).Last) = Names_Text (Names (B).First .. Names (B).Last)
            then
               Fail ("Duplicate capture group name");
               Release;
               return;
            end if;
         end loop;
      end loop;
      Emit (I_Save, 0);
      Gen (Root);
      Emit (I_Save, 1);
      Emit (I_Match);
      if Failed then
         Release;
         return;
      end if;
      P := new Pattern (C_Len, R_Count, C_Count, G_Count, NT_Count, Regs);
      P.Flags := F;
      P.Code := Code_Array (Code (1 .. C_Len));
      P.Ranges := Range_Array (Ranges (1 .. R_Count));
      P.Classes := Class_Array (Classes (1 .. C_Count));
      P.Names := Name_Array (Names (1 .. G_Count));
      P.Names_Text := Names_Text (1 .. NT_Count);
      Release;
   end Compile;

   ------------------------------------------------------------------ match

   type Entry_Kind is (Branch, Restore_Cap, Restore_Reg);
   type Back_Entry is record
      Kind : Entry_Kind := Branch;
      A    : Natural := 0;     --  pc, or the capture / register
      B    : Integer := 0;     --  position, or the old value
   end record;

   --  The backtrack stack: it starts small and doubles, up to Max_Back.
   --  One is kept from match to match (a match never runs another), and
   --  given back when a match has made it larger than Keep_Back.
   Max_Back  : constant := 2**20;
   Keep_Back : constant := 2**12;
   type Back_Array is array (Positive range <>) of Back_Entry;
   type Back_Access is access Back_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Back_Array, Back_Access);
   Back : Back_Access := new Back_Array (1 .. 256);

   procedure Match (P : Pattern; S : Unit_Array; From : Natural; Sticky : Boolean; Caps : out Capture_Array;
                    Found : out Boolean; Too_Long : out Boolean)
   is
      U   : constant Boolean := P.Flags.Unicode or else P.Flags.Unicode_Sets;
      IC  : constant Boolean := P.Flags.Ignore_Case;
      Len : constant Natural := S'Length;
      NC  : constant Natural := 2 * (P.Group_Len + 1);
      Cap : Capture_Array (0 .. NC - 1) := [others => -1];
      Reg : Capture_Array (1 .. Natural'Max (P.Regs, 1)) := [others => -1];

      Top  : Natural := 0;
      Steps : Natural := 0;
      Budget : constant Natural := 2_000_000_000;
      Gave_Up : Boolean := False;

      --  The character at 0-based I, and its width (a pair with u).
      procedure Char_At (I : Natural; C : out Natural; W : out Natural) is
         X : constant Natural := Natural (S (S'First + I));
      begin
         W := 1;
         C := X;
         if U and then X in 16#D800# .. 16#DBFF# and then I + 1 < Len
           and then Natural (S (S'First + I + 1)) in 16#DC00# .. 16#DFFF#
         then
            C := 16#10000# + (X - 16#D800#) * 1024 + (Natural (S (S'First + I + 1)) - 16#DC00#);
            W := 2;
         end if;
      end Char_At;

      --  The character ending at I (exclusive), for lookbehind and \b.
      function Unit_At (I : Natural) return Natural is (Natural (S (S'First + I)));

      function In_Class (K : Positive; C : Natural) return Boolean is
         Cl : Class_Rec renames P.Classes (K);
         function Has (X : Natural) return Boolean is
         begin
            for J in Cl.First .. Cl.Last loop
               if X in P.Ranges (J).Lo .. P.Ranges (J).Hi then
                  return True;
               end if;
            end loop;
            return False;
         end Has;
         R : Boolean := Has (C);
      begin
         if not R and then IC and then C <= 16#FFFF# then
            declare
               use Ada.Wide_Characters.Handling;
               W : constant Wide_Character := Wide_Character'Val (C);
            begin
               R := Has (Wide_Character'Pos (To_Upper (W))) or else Has (Wide_Character'Pos (To_Lower (W)));
            end;
         end if;
         return R /= Cl.Negated;
      end In_Class;

      function Word_Before (I : Natural) return Boolean is (I > 0 and then Is_Word (Unit_At (I - 1)));
      function Word_At (I : Natural) return Boolean is (I < Len and then Is_Word (Unit_At (I)));

      procedure Push (E : Back_Entry; Ok : out Boolean) is
      begin
         if Top = Max_Back then
            Gave_Up := True;
            Ok := False;
            return;
         end if;
         if Top = Back'Last then
            declare
               Bigger : constant Back_Access := new Back_Array (1 .. Natural'Min (2 * Back'Last, Max_Back));
            begin
               Bigger (1 .. Top) := Back (1 .. Top);
               Free (Back);
               Back := Bigger;
            end;
         end if;
         Top := Top + 1;
         Back (Top) := E;
         Ok := True;
      end Push;

      --  Run from PC at Pos; Need_End >= 0: the match must end there.
      function Run (PC0 : Positive; Pos0 : Natural; Need_End : Integer) return Boolean is
         Base : constant Natural := Top;
         PC   : Positive := PC0;
         Pos  : Natural := Pos0;
         Ok   : Boolean;

         --  Back to the last choice: False when there is none.
         function Backtrack return Boolean is
         begin
            while Top > Base loop
               declare
                  E : constant Back_Entry := Back (Top);
               begin
                  Top := Top - 1;
                  case E.Kind is
                     when Branch =>
                        PC := E.A;
                        Pos := E.B;
                        return True;
                     when Restore_Cap =>
                        Cap (E.A) := E.B;
                     when Restore_Reg =>
                        Reg (E.A) := E.B;
                  end case;
               end;
            end loop;
            return False;
         end Backtrack;
      begin
         loop
            Steps := Steps + 1;
            if Steps > Budget or else Gave_Up then
               Gave_Up := True;
               Top := Base;
               return False;
            end if;
            declare
               I    : Instruction renames P.Code (PC);
               Fail : Boolean := False;
            begin
               case I.Kind is
                  when I_Char | I_Any | I_Dot | I_Class =>
                     if Pos >= Len then
                        Fail := True;
                     else
                        declare
                           C, W : Natural;
                        begin
                           Char_At (Pos, C, W);
                           case I.Kind is
                              when I_Char => Fail := (if IC then Canon (C, U) /= I.A else C /= I.A);
                              when I_Dot => Fail := Is_Line_Terminator (C);
                              when I_Class => Fail := not In_Class (I.A, C);
                              when others => null;
                           end case;
                           if not Fail then
                              Pos := Pos + W;
                              PC := PC + 1;
                           end if;
                        end;
                     end if;
                  when I_Split =>
                     Push ((Branch, I.B, Pos), Ok);
                     if Ok then
                        PC := I.A;
                     else
                        Top := Base;
                        return False;
                     end if;
                  when I_Jump =>
                     PC := I.A;
                  when I_Save =>
                     Push ((Restore_Cap, I.A, Cap (I.A)), Ok);
                     if not Ok then
                        Top := Base;
                        return False;
                     end if;
                     Cap (I.A) := Pos;
                     PC := PC + 1;
                  when I_Reset =>
                     for K in I.A .. I.B loop
                        if Cap (K) /= -1 then
                           Push ((Restore_Cap, K, Cap (K)), Ok);
                           Cap (K) := -1;
                        end if;
                     end loop;
                     PC := PC + 1;
                  when I_Bol =>
                     if Pos = 0 or else (P.Flags.Multiline and then Is_Line_Terminator (Unit_At (Pos - 1))) then
                        PC := PC + 1;
                     else
                        Fail := True;
                     end if;
                  when I_Eol =>
                     if Pos = Len or else (P.Flags.Multiline and then Is_Line_Terminator (Unit_At (Pos))) then
                        PC := PC + 1;
                     else
                        Fail := True;
                     end if;
                  when I_Word_B | I_Not_Word_B =>
                     if (Word_Before (Pos) /= Word_At (Pos)) = (I.Kind = I_Word_B) then
                        PC := PC + 1;
                     else
                        Fail := True;
                     end if;
                  when I_Mark =>
                     Push ((Restore_Reg, I.A, Reg (I.A)), Ok);
                     Reg (I.A) := Pos;
                     PC := PC + 1;
                  when I_Progress =>
                     if Reg (I.A) = Pos then
                        Fail := True;
                     else
                        PC := PC + 1;
                     end if;
                  when I_Back =>
                     declare
                        B0 : constant Integer := Cap (2 * I.A);
                        B1 : constant Integer := Cap (2 * I.A + 1);
                     begin
                        if B0 < 0 or else B1 < 0 then
                           PC := PC + 1;
                        elsif Pos + (B1 - B0) > Len then
                           Fail := True;
                        else
                           for K in 0 .. B1 - B0 - 1 loop
                              declare
                                 X : constant Natural := Unit_At (B0 + K);
                                 Y : constant Natural := Unit_At (Pos + K);
                              begin
                                 if X /= Y and then not (IC and then Canon (X, U) = Canon (Y, U)) then
                                    Fail := True;
                                    exit;
                                 end if;
                              end;
                           end loop;
                           if not Fail then
                              Pos := Pos + (B1 - B0);
                              PC := PC + 1;
                           end if;
                        end if;
                     end;
                  when I_Look =>
                     declare
                        Saved  : constant Capture_Array := Cap;
                        Hit    : Boolean := False;
                        Ahead  : constant Boolean := I.A <= 1;
                        Wanted : constant Boolean := I.A = 0 or else I.A = 2;
                     begin
                        if Ahead then
                           Hit := Run (PC + 1, Pos, -1);
                        else
                           for Q in reverse 0 .. Pos loop
                              Hit := Run (PC + 1, Q, Pos);
                              exit when Hit or else Gave_Up;
                           end loop;
                        end if;
                        if Gave_Up then
                           Top := Base;
                           return False;
                        end if;
                        if Hit = Wanted then
                           if Wanted then
                              --  Its captures stay, undone if this fails later.
                              for K in Cap'Range loop
                                 if Cap (K) /= Saved (K) then
                                    Push ((Restore_Cap, K, Saved (K)), Ok);
                                 end if;
                              end loop;
                           else
                              Cap := Saved;
                           end if;
                           PC := I.B;
                        else
                           Cap := Saved;
                           Fail := True;
                        end if;
                     end;
                  when I_Match =>
                     if Need_End < 0 or else Pos = Need_End then
                        Top := Base;
                        return True;
                     end if;
                     Fail := True;
               end case;
               if Fail and then not Backtrack then
                  return False;
               end if;
            end;
         end loop;
      end Run;

      procedure Shrink is
      begin
         if Back'Last > Keep_Back then
            Free (Back);
            Back := new Back_Array (1 .. 256);
         end if;
      end Shrink;

      --  What every match must start with, when the program says so before
      --  its first choice: a character or a class, 0 when neither.
      function First_Test return Natural is
      begin
         if not U and then not IC then
            for K in P.Code'Range loop
               case P.Code (K).Kind is
                  when I_Save | I_Reset | I_Mark => null;
                  when I_Char | I_Class => return K;
                  when others => return 0;
               end case;
            end loop;
         end if;
         return 0;
      end First_Test;

      Need  : constant Natural := First_Test;
      Start : Natural := From;
   begin
      Found := False;
      Too_Long := False;
      Caps := [others => -1];
      --  A sub-run ends in I_Match when the pattern's own end does: the
      --  main program's last instruction.
      while Start <= Len loop
         if Need > 0 and then not Sticky then
            if P.Code (Need).Kind = I_Char then
               while Start < Len and then Unit_At (Start) /= P.Code (Need).A loop
                  Start := Start + 1;
               end loop;
            else
               while Start < Len and then not In_Class (P.Code (Need).A, Unit_At (Start)) loop
                  Start := Start + 1;
               end loop;
            end if;
            exit when Start = Len;
         end if;
         Cap := [others => -1];
         Reg := [others => -1];
         Top := 0;
         if Run (1, Start, -1) then
            Found := True;
            Caps (Caps'First .. Caps'First + NC - 1) := Cap;
            Shrink;
            return;
         end if;
         if Gave_Up then
            Too_Long := True;
            Shrink;
            return;
         end if;
         exit when Sticky;
         --  With u, never start inside a pair.
         if U and then Start < Len and then Unit_At (Start) in 16#D800# .. 16#DBFF# and then Start + 1 < Len
           and then Unit_At (Start + 1) in 16#DC00# .. 16#DFFF#
         then
            Start := Start + 2;
         else
            Start := Start + 1;
         end if;
      end loop;
      Shrink;
   end Match;

end Interpres.Regex;
