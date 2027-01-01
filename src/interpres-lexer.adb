package body Interpres.Lexer with SPARK_Mode is

   function Spelling (P : Real_Punctuator) return String is
     (case P is
         when Left_Brace => "{", when Right_Brace => "}", when Left_Paren => "(", when Right_Paren => ")",
         when Left_Bracket => "[", when Right_Bracket => "]", when Dot => ".", when Ellipsis => "...",
         when Semicolon => ";", when Comma => ",", when Less => "<", when Greater => ">",
         when Less_Equal => "<=", when Greater_Equal => ">=", when Equal => "==", when Not_Equal => "!=",
         when Strict_Equal => "===", when Strict_Not_Equal => "!==", when Plus => "+", when Minus => "-",
         when Star => "*", when Percent => "%", when Star_Star => "**", when Plus_Plus => "++",
         when Minus_Minus => "--", when Shift_Left => "<<", when Shift_Right => ">>",
         when Shift_Right_Unsigned => ">>>", when Ampersand => "&", when Bar => "|", when Caret => "^",
         when Bang => "!", when Tilde => "~", when And_And => "&&", when Or_Or => "||",
         when Question_Question => "??", when Question => "?", when Question_Dot => "?.", when Colon => ":",
         when Assign => "=", when Plus_Assign => "+=", when Minus_Assign => "-=", when Star_Assign => "*=",
         when Percent_Assign => "%=", when Star_Star_Assign => "**=", when Shift_Left_Assign => "<<=",
         when Shift_Right_Assign => ">>=", when Shift_Right_Unsigned_Assign => ">>>=",
         when Ampersand_Assign => "&=", when Bar_Assign => "|=", when Caret_Assign => "^=",
         when And_And_Assign => "&&=", when Or_Or_Assign => "||=", when Question_Question_Assign => "??=",
         when Arrow => "=>", when Slash => "/", when Slash_Assign => "/=");

   function Point_At (S : Text; I : Positive) return Scalar is
      C   : Scalar;
      Len : Natural;
   begin
      Decode (S, I, C, Len);
      return C;
   end Point_At;

   function Is_Byte (S : Text; I : Integer; C : Character) return Boolean is
     (I in S'Range and then S (I) = Byte (Character'Pos (C)));

   function Is_Digit (S : Text; I : Integer) return Boolean is (I in S'Range and then S (I) in 16#30# .. 16#39#);

   function Hex_Value (B : Byte) return Integer is
     (case B is
         when 16#30# .. 16#39# => Integer (B) - 16#30#,
         when 16#41# .. 16#46# => Integer (B) - 16#41# + 10,
         when 16#61# .. 16#66# => Integer (B) - 16#61# + 10,
         when others => -1)
   with Post => Hex_Value'Result in -1 .. 15;

   ------------------------------------------------------------------------
   --  Identifiers
   ------------------------------------------------------------------------

   --  A \u escape at S (I): \uXXXX or \u{X...}, its value and its length;
   --  Length 0 if it is not one.
   procedure Unicode_Escape (S : Text; I : Positive; Value : out Natural; Length : out Natural)
   with Post => (if Length > 0 then Length >= 5 and then I + Length - 1 <= S'Last and then Value <= 16#10FFFF#)
   is
   begin
      Value := 0;
      Length := 0;
      if not (Is_Byte (S, I, '\') and then Is_Byte (S, I + 1, 'u')) then
         return;
      elsif Is_Byte (S, I + 2, '{') then
         declare
            J : Positive := I + 3;
            V : Natural := 0;
         begin
            while J <= S'Last and then Hex_Value (S (J)) >= 0 loop
               pragma Loop_Invariant (J in I + 3 .. S'Last and then V <= 16#10FFFF#);
               pragma Loop_Variant (Increases => J);
               V := V * 16 + Hex_Value (S (J));
               if V > 16#10FFFF# then
                  return;
               end if;
               J := J + 1;
            end loop;
            if J > I + 3 and then Is_Byte (S, J, '}') then
               Value := V;
               Length := J - I + 1;
            end if;
         end;
      elsif I + 5 <= S'Last then
         declare
            V : Natural := 0;
         begin
            for K in 2 .. 5 loop
               pragma Loop_Invariant
                 (V < (case K is when 2 => 1, when 3 => 16#10#, when 4 => 16#100#, when others => 16#1000#));
               if Hex_Value (S (I + K)) < 0 then
                  return;
               end if;
               V := V * 16 + Hex_Value (S (I + K));
            end loop;
            Value := V;
            Length := 6;
         end;
      end if;
   end Unicode_Escape;

   --  An IdentifierName from First (where an IdentifierStartChar or an
   --  escape is). Last is its last byte; Ok is False when an escape is
   --  malformed or names a character the rule does not allow there.
   procedure Scan_Identifier
     (S : Text; First : Positive; Last : out Natural; Escaped : out Boolean; Ok : out Boolean)
   with Pre  => First <= S'Last,
        Post => (if Ok then Last in First .. S'Last
                            and then (if not Escaped then Plain_Identifier (S, First, Last))
                 else Last in First .. S'Last)
   is
      I : Positive := First;
   begin
      Escaped := False;
      Ok := True;
      Last := First;
      loop
         pragma Loop_Invariant (I in First .. S'Last + 1 and then Last in First .. S'Last);
         pragma Loop_Invariant (I = First or else Last = I - 1);
         pragma Loop_Invariant
           (if not Escaped and then I > First
            then Form_Length (S, First) > 0 and then Is_Identifier_Start (Point_At (S, First))
                 and then (for all J in First .. I - 1 =>
                             (if Starts (S, J)
                              then Form_Length (S, J) > 0 and then Form_Length (S, J) - 1 <= I - 1 - J
                                   and then Is_Identifier_Part (Point_At (S, J)))));
         pragma Loop_Variant (Increases => I);
         exit when I > S'Last;
         if S (I) = Byte (Character'Pos ('\')) then
            declare
               V, L : Natural;
            begin
               Unicode_Escape (S, I, V, L);
               if L = 0 or else V not in Scalar
                 or else not (if I = First then Identifier_Start (V) else Identifier_Part (V))
               then
                  Ok := False;
                  Last := (if L > 0 then I + L - 1 else I);
                  return;
               end if;
               Escaped := True;
               Last := I + L - 1;
               I := I + L;
            end;
         else
            declare
               L : constant Natural := Form_Length (S, I);
            begin
               exit when L = 0;
               declare
                  C : constant Scalar := Point_At (S, I);
               begin
                  exit when not (if I = First then Identifier_Start (C) else Identifier_Part (C));
                  if I = First then
                     Lemma_Start_Is_Part (C);   --  the start is a part too
                  end if;
                  --  The bytes after the first are continuation bytes.
                  pragma Assert (for all K in 1 .. L - 1 => not Starts (S, I + K));
                  Last := I + L - 1;
                  I := I + L;
               end;
            end;
         end if;
      end loop;
      if I = First then
         Ok := False;   --  cannot be: the caller saw a start here
      end if;
   end Scan_Identifier;

   ------------------------------------------------------------------------
   --  Numbers, strings, templates, regular expressions: their extent here,
   --  their values elsewhere.
   ------------------------------------------------------------------------

   --  Digits of a radix from I, with single underscores between digits.
   --  Last is the last digit (I - 1 for none); Ok False for a misplaced
   --  underscore.
   procedure Scan_Digits (S : Text; I : Positive; Radix : Positive; Last : out Natural; Ok : out Boolean)
   with Pre  => Radix in 2 | 8 | 10 | 16 and then I <= S'Last + 1,
        Post => Last in I - 1 .. S'Last
   is
      J : Positive := I;
   begin
      Ok := True;
      Last := I - 1;
      while J <= S'Last loop
         pragma Loop_Invariant (J in I .. S'Last and then Last in I - 1 .. J - 1);
         pragma Loop_Variant (Increases => J);
         if Hex_Value (S (J)) in 0 .. Radix - 1 then
            Last := J;
         elsif S (J) = Byte (Character'Pos ('_')) then
            if Last /= J - 1 or else Last < I or else J = S'Last or else Hex_Value (S (J + 1)) not in 0 .. Radix - 1
            then
               Ok := False;
               Last := J;
               return;
            end if;
         else
            exit;
         end if;
         J := J + 1;
      end loop;
   end Scan_Digits;

   --  A NumericLiteral from First (a digit, or a dot before one).
   procedure Scan_Number (S : Text; First : Positive; Last : out Natural; Ok : out Boolean)
   with Pre  => First <= S'Last,
        Post => Last in First .. S'Last
   is
      L    : Natural;
      Good : Boolean;
      Int  : Boolean := True;   --  no fraction, no exponent: a BigInt may follow
   begin
      Ok := True;
      if Is_Byte (S, First, '0') and then First < S'Last
        and then S (First + 1) in Character'Pos ('x') | Character'Pos ('X') | Character'Pos ('o')
                                  | Character'Pos ('O') | Character'Pos ('b') | Character'Pos ('B')
      then
         Scan_Digits (S, First + 2,
                      (case S (First + 1) is when Character'Pos ('x') | Character'Pos ('X') => 16,
                                             when Character'Pos ('o') | Character'Pos ('O') => 8,
                                             when others => 2),
                      L, Good);
         if L < First + 2 or else not Good then
            Ok := False;
            Last := Natural'Max (L, First + 1);
            return;
         end if;
         Last := L;
      elsif Is_Byte (S, First, '0') and then Is_Digit (S, First + 1) then
         --  Legacy octal (or decimal, past an 8 or 9): no separators, no BigInt.
         Last := First + 1;
         while Last < S'Last and then Is_Digit (S, Last + 1) loop
            pragma Loop_Invariant (Last in First + 1 .. S'Last - 1);
            pragma Loop_Variant (Increases => Last);
            Last := Last + 1;
         end loop;
         Int := False;
         if (for some K in First .. Last => S (K) in 16#38# .. 16#39#) and then Is_Byte (S, Last + 1, '.') then
            Scan_Digits (S, Last + 2, 10, L, Good);
            Last := Natural'Max (L, Last + 1);
            Ok := Good;
         end if;
      else
         --  DecimalLiteral: digits [. digits] [exponent], or . digits [exponent].
         if Is_Byte (S, First, '.') then
            Scan_Digits (S, First + 1, 10, L, Good);
            Int := False;
         else
            Scan_Digits (S, First, 10, L, Good);
            if Good and then Is_Byte (S, L + 1, '.') then
               Int := False;
               if L + 2 <= S'Last + 1 then
                  Scan_Digits (S, L + 2, 10, L, Good);
                  L := Natural'Max (L, First + 1);
               end if;
            end if;
         end if;
         if not Good or else L < First then
            Ok := False;
            Last := Natural'Max (L, First);
            return;
         end if;
         Last := L;
         if Last < S'Last and then S (Last + 1) in Character'Pos ('e') | Character'Pos ('E') then
            declare
               E : Positive := Last + 2;
            begin
               if Is_Byte (S, E, '+') or else Is_Byte (S, E, '-') then
                  E := E + 1;
               end if;
               if E > S'Last + 1 then
                  Ok := False;
                  Last := S'Last;
                  return;
               end if;
               Scan_Digits (S, E, 10, L, Good);
               if L < E or else not Good then
                  Ok := False;
                  Last := Natural'Max (L, Natural'Min (E, S'Last));
                  return;
               end if;
               Last := L;
               Int := False;
            end;
         end if;
      end if;
      if Int and then Is_Byte (S, Last + 1, 'n') then
         Last := Last + 1;   --  a BigInt
      end if;
      --  12.9.3: what follows must not be an IdentifierStart or a digit.
      if Last < S'Last then
         if Is_Digit (S, Last + 1) or else Is_Byte (S, Last + 1, '\') then
            Ok := False;
         elsif Form_Length (S, Last + 1) > 0 and then Identifier_Start (Point_At (S, Last + 1)) then
            Ok := False;
         end if;
      end if;
   end Scan_Number;

   --  Past a backslash at I in a string or template: the escape's last byte
   --  (a line terminator is passed over whole, CR LF together).
   function Escape_End (S : Text; I : Positive) return Positive is
     (if I = S'Last then I
      elsif Form_Length (S, I + 1) = 0 then I + 1
      elsif Is_Byte (S, I + 1, ASCII.CR) and then Is_Byte (S, I + 2, ASCII.LF) then I + 2
      else I + Form_Length (S, I + 1))
   with Pre => I <= S'Last, Post => Escape_End'Result in I .. S'Last;

   --  A string literal from its opening quote at First.
   procedure Scan_String (S : Text; First : Positive; Last : out Natural; Ok : out Boolean)
   with Pre  => First <= S'Last,
        Post => Last in First .. S'Last
   is
      Quote : constant Byte := S (First);
      I     : Positive := First + 1;
   begin
      while I <= S'Last loop
         pragma Loop_Invariant (I in First + 1 .. S'Last);
         pragma Loop_Variant (Increases => I);
         if S (I) = Quote then
            Last := I;
            Ok := True;
            return;
         elsif S (I) in 16#0A# | 16#0D# then
            exit;   --  a line terminator ends it short (LS and PS do not)
         elsif S (I) = Byte (Character'Pos ('\')) then
            I := Escape_End (S, I);
         end if;
         I := I + 1;
      end loop;
      Last := Natural'Min (Natural'Max (I - 1, First), S'Last);
      Ok := False;
   end Scan_String;

   --  A template's part, its characters from First (after ` or }): to a
   --  closing ` (Closed) or to ${.
   procedure Scan_Template (S : Text; From : Positive; Last : out Natural; Closed, Ok : out Boolean)
   with Pre  => From <= S'Last + 1 and then From >= 2,
        Post => Last in From - 1 .. S'Last
   is
      I : Positive := From;
   begin
      Closed := False;
      while I <= S'Last loop
         pragma Loop_Invariant (I in From .. S'Last);
         pragma Loop_Variant (Increases => I);
         if S (I) = Byte (Character'Pos ('`')) then
            Last := I;
            Closed := True;
            Ok := True;
            return;
         elsif Is_Byte (S, I, '$') and then Is_Byte (S, I + 1, '{') then
            Last := I + 1;
            Ok := True;
            return;
         elsif S (I) = Byte (Character'Pos ('\')) then
            I := Escape_End (S, I);
         end if;
         I := I + 1;
      end loop;
      Last := S'Last;
      Ok := False;
   end Scan_Template;

   --  A regular expression literal from its slash at First: the body (no
   --  line terminator, a slash inside [...] or escaped does not end it),
   --  then the flags.
   procedure Scan_Reg_Exp (S : Text; First : Positive; Last : out Natural; Ok : out Boolean)
   with Pre  => First <= S'Last,
        Post => Last in First .. S'Last
   is
      I        : Positive := First + 1;
      In_Class : Boolean := False;
   begin
      Ok := False;
      Last := First;
      while I <= S'Last loop
         pragma Loop_Invariant (I in First + 1 .. S'Last and then Last in First .. S'Last);
         pragma Loop_Variant (Increases => I);
         exit when S (I) in 16#0A# | 16#0D#
           or else (Form_Length (S, I) = 3 and then Is_Line_Terminator (Point_At (S, I)));
         if S (I) = Byte (Character'Pos ('\')) then
            exit when I = S'Last or else S (I + 1) in 16#0A# | 16#0D#;
            I := I + 1;
         elsif S (I) = Byte (Character'Pos ('[')) then
            In_Class := True;
         elsif S (I) = Byte (Character'Pos (']')) then
            In_Class := False;
         elsif S (I) = Byte (Character'Pos ('/')) and then not In_Class then
            Last := I;
            Ok := I > First + 1;   --  an empty body is a comment, not a regular expression
            --  The flags: IdentifierPartChars.
            while Last < S'Last and then Form_Length (S, Last + 1) > 0
              and then Identifier_Part (Point_At (S, Last + 1))
            loop
               pragma Loop_Invariant (Last in I .. S'Last - 1);
               pragma Loop_Variant (Increases => Last);
               Last := Last + Form_Length (S, Last + 1);
               exit when Last >= S'Last;
            end loop;
            Last := Natural'Min (Last, S'Last);
            return;
         end if;
         Last := I;
         I := I + 1;
      end loop;
      Last := Natural'Min (Natural'Max (Last, First), S'Last);
   end Scan_Reg_Exp;

   ------------------------------------------------------------------------
   --  Punctuators
   ------------------------------------------------------------------------

   --  Each punctuator's first byte and length, so that a punctuator that
   --  cannot be the one here is passed over without making its text.
   type Head_Table is array (Real_Punctuator) of Byte;
   type Width_Table is array (Real_Punctuator) of Positive;
   Heads  : constant Head_Table  := [for P in Real_Punctuator => Byte (Character'Pos (Spelling (P) (1)))];
   Widths : constant Width_Table := [for P in Real_Punctuator => Spelling (P)'Length];

   --  The longest punctuator spelled at First, if any.
   procedure Scan_Punctuator (S : Text; First : Positive; G : Goal; P : out Punctuator_Kind)
   with Pre  => First <= S'Last,
        Post => (if P /= None then Spells (S, First, P) and then Longest (S, First, P, G))
   is
      Best : Natural := 0;
   begin
      P := None;
      for Q in Real_Punctuator loop
         pragma Loop_Invariant (if P = None then Best = 0 else P in Real_Punctuator
                                and then Best = Spelling (P)'Length and then Spells (S, First, P));
         pragma Loop_Invariant
           (for all R in Real_Punctuator'First .. Real_Punctuator'Pred (Q) =>
              (if Spelling (R)'Length > Best and then Spells (S, First, R)
               then (R = Question_Dot and then First + 2 <= S'Last and then S (First + 2) in 16#30# .. 16#39#)
                    or else (G = Reg_Exp and then R in Slash | Slash_Assign)));
         if Heads (Q) = S (First) and then Widths (Q) > Best and then Spells (S, First, Q)
           and then not (Q = Question_Dot and then First + 2 <= S'Last and then S (First + 2) in 16#30# .. 16#39#)
           and then not (G = Reg_Exp and then Q in Slash | Slash_Assign)
         then
            P := Q;
            Best := Widths (Q);
         end if;
      end loop;
   end Scan_Punctuator;

   ------------------------------------------------------------------------
   --  Next
   ------------------------------------------------------------------------

   procedure Next
     (S        : Text;
      Pos      : Positive;
      G        : Goal;
      T        : out Token;
      Next_Pos : out Positive)
   is
      I  : Positive := Pos;
      NL : Boolean := False;

      procedure Give (K : Token_Kind; Last : Natural)
      with Pre  => I <= S'Last and then Last in I .. S'Last,
           Post => T.Kind = K and then T.First = I and then T.Last = Last and then Next_Pos = Last + 1
      is
      begin
         T := (Kind => K, First => I, Last => Last, Newline_Before => NL, others => <>);
         Next_Pos := Last + 1;
      end Give;
   begin
      --  White space, line terminators and comments.
      loop
         pragma Loop_Invariant (I in Pos .. S'Last + 1);
         pragma Loop_Variant (Increases => I);
         exit when I > S'Last;
         declare
            B : constant Byte := S (I);
         begin
            if B in 16#20# | 16#09# | 16#0B# | 16#0C# then
               I := I + 1;
            elsif B in 16#0A# | 16#0D# then
               NL := True;
               I := I + 1;
            elsif B = Byte (Character'Pos ('/')) and then Is_Byte (S, I + 1, '/') then
               --  To the line's end, the terminator left for the next round.
               declare
                  Start : constant Positive := I;
               begin
                  I := I + 2;
                  while I <= S'Last and then S (I) not in 16#0A# | 16#0D#
                    and then not (Form_Length (S, I) = 3 and then Is_Line_Terminator (Point_At (S, I)))
                  loop
                     pragma Loop_Invariant (I in Start + 2 .. S'Last);
                     pragma Loop_Variant (Increases => I);
                     I := I + 1;
                  end loop;
               end;
            elsif B = Byte (Character'Pos ('/')) and then Is_Byte (S, I + 1, '*') then
               declare
                  J : Positive := I + 2;
               begin
                  loop
                     pragma Loop_Invariant (J in I + 2 .. S'Last + 1);
                     pragma Loop_Variant (Increases => J);
                     if J >= S'Last then
                        Give (Invalid, S'Last);   --  a comment never closed
                        return;
                     end if;
                     exit when Is_Byte (S, J, '*') and then Is_Byte (S, J + 1, '/');
                     if S (J) in 16#0A# | 16#0D#
                       or else (Form_Length (S, J) = 3 and then Is_Line_Terminator (Point_At (S, J)))
                     then
                        NL := True;   --  12.4: a comment with a line terminator is one
                     end if;
                     J := J + 1;
                  end loop;
                  I := J + 2;
               end;
            elsif B = Byte (Character'Pos ('#')) and then I = 1 and then Is_Byte (S, 2, '!') then
               --  A hashbang comment, at the very start only.
               I := 3;
               while I <= S'Last and then S (I) not in 16#0A# | 16#0D# loop
                  pragma Loop_Invariant (I in 3 .. S'Last);
                  pragma Loop_Variant (Increases => I);
                  I := I + 1;
               end loop;
            elsif B >= 16#80# then
               declare
                  L : constant Natural := Form_Length (S, I);
               begin
                  if L = 0 then
                     Give (Invalid, I);   --  not UTF-8
                     return;
                  end if;
                  declare
                     C : constant Scalar := Point_At (S, I);
                  begin
                     if Is_Line_Terminator (C) then
                        NL := True;
                     elsif not White_Space (C) then
                        exit;
                     end if;
                     I := I + L;
                  end;
               end;
            else
               exit;
            end if;
         end;
      end loop;

      if I > S'Last then
         T := (Kind => End_Of_Input, First => S'Last + 1, Last => S'Last, Newline_Before => NL, others => <>);
         Next_Pos := S'Last + 1;
         return;
      end if;

      declare
         B : constant Byte := S (I);
      begin
         if G = Template_Tail and then B = Byte (Character'Pos ('}')) then
            --  The } that ends a substitution: the template goes on after it.
            declare
               Last           : Natural;
               Closed, Good   : Boolean;
            begin
               Scan_Template (S, I + 1, Last, Closed, Good);
               Give ((if Good then Template else Invalid), Natural'Max (Last, I));
               T.Template_End := Closed;
            end;
         elsif B = Byte (Character'Pos ('\'))
           or else (Form_Length (S, I) > 0 and then Identifier_Start (Point_At (S, I)))
         then
            declare
               Last        : Natural;
               Esc, Good   : Boolean;
            begin
               Scan_Identifier (S, I, Last, Esc, Good);
               Give ((if Good then Identifier else Invalid), Last);
               T.Escaped := Esc;
            end;
         elsif B = Byte (Character'Pos ('#')) and then I < S'Last
           and then (Is_Byte (S, I + 1, '\')
                     or else (Form_Length (S, I + 1) > 0 and then Identifier_Start (Point_At (S, I + 1))))
         then
            declare
               Last        : Natural;
               Esc, Good   : Boolean;
            begin
               Scan_Identifier (S, I + 1, Last, Esc, Good);
               Give ((if Good then Private_Name else Invalid), Last);
               T.Escaped := Esc;
            end;
         elsif B in 16#30# .. 16#39# or else (B = Byte (Character'Pos ('.')) and then Is_Digit (S, I + 1)) then
            declare
               Last : Natural;
               Good : Boolean;
            begin
               Scan_Number (S, I, Last, Good);
               Give ((if Good then Numeric else Invalid), Last);
            end;
         elsif B in Character'Pos ('"') | Character'Pos (''') then
            declare
               Last : Natural;
               Good : Boolean;
            begin
               Scan_String (S, I, Last, Good);
               Give ((if Good then String_Literal else Invalid), Last);
            end;
         elsif B = Byte (Character'Pos ('`')) then
            declare
               Last          : Natural;
               Closed, Good  : Boolean;
            begin
               Scan_Template (S, I + 1, Last, Closed, Good);
               Give ((if Good then Template else Invalid), Natural'Max (Last, I));
               T.Template_End := Closed;
            end;
         elsif B = Byte (Character'Pos ('/')) and then G = Reg_Exp then
            declare
               Last : Natural;
               Good : Boolean;
            begin
               Scan_Reg_Exp (S, I, Last, Good);
               Give ((if Good then Regular_Expression else Invalid), Last);
            end;
         else
            declare
               P : Punctuator_Kind;
            begin
               Scan_Punctuator (S, I, G, P);
               if P = None then
                  Give (Invalid, Natural'Min (S'Last, I + Natural'Max (Form_Length (S, I), 1) - 1));
               else
                  Give (Punctuator, I + Widths (P) - 1);
                  T.Punct := P;
               end if;
            end;
         end if;
      end;
   end Next;

end Interpres.Lexer;
