--  ECMA-262 clause 12, the lexical grammar: source text (UTF-8) into
--  tokens, one at a time, as the parser asks for them.
--
--  What is proved of each token (beyond the absence of run-time errors):
--  it lies after the position asked for, inside the text; an identifier
--  is an IdentifierStartChar and then IdentifierPartChars, and the longest
--  such (the character after it cannot continue it); a punctuator is
--  spelled as the specification spells it, and no longer punctuator is
--  spelled at its start (maximal munch).
with Interpres.UTF8;       use Interpres.UTF8;
with Interpres.Characters; use Interpres.Characters;

package Interpres.Lexer with SPARK_Mode is

   type Token_Kind is
     (End_Of_Input,
      Identifier,       --  IdentifierName (a reserved word too: the parser tells them apart)
      Private_Name,     --  #name
      Punctuator,
      Numeric,          --  NumericLiteral, BigInt ones too
      String_Literal,
      Template,         --  a template's part: `...` or `...${, }...${ or }...`
      Regular_Expression,
      Invalid);         --  text no token can begin with, or one cut short

   type Punctuator_Kind is
     (None,
      Left_Brace, Right_Brace, Left_Paren, Right_Paren, Left_Bracket, Right_Bracket,
      Dot, Ellipsis, Semicolon, Comma, Less, Greater, Less_Equal, Greater_Equal,
      Equal, Not_Equal, Strict_Equal, Strict_Not_Equal,
      Plus, Minus, Star, Percent, Star_Star, Plus_Plus, Minus_Minus,
      Shift_Left, Shift_Right, Shift_Right_Unsigned, Ampersand, Bar, Caret,
      Bang, Tilde, And_And, Or_Or, Question_Question, Question, Question_Dot, Colon,
      Assign, Plus_Assign, Minus_Assign, Star_Assign, Percent_Assign, Star_Star_Assign,
      Shift_Left_Assign, Shift_Right_Assign, Shift_Right_Unsigned_Assign,
      Ampersand_Assign, Bar_Assign, Caret_Assign, And_And_Assign, Or_Or_Assign,
      Question_Question_Assign, Arrow, Slash, Slash_Assign);

   subtype Real_Punctuator is Punctuator_Kind range Left_Brace .. Slash_Assign;

   --  Each punctuator's spelling, as 12.8 gives it.
   function Spelling (P : Real_Punctuator) return String
   with Post => Spelling'Result'First = 1 and then Spelling'Result'Length in 1 .. 4;

   --  What a slash means here: division (after an expression) or the
   --  start of a regular expression (where an expression begins). The
   --  parser knows; 12 calls the two goals InputElementDiv and
   --  InputElementRegExp.
   type Goal is (Div, Reg_Exp, Template_Tail);

   type Token is record
      Kind           : Token_Kind := End_Of_Input;
      First          : Positive := 1;        --  its bytes: First .. Last
      Last           : Natural := 0;
      Newline_Before : Boolean := False;     --  a line terminator since the last token
      Punct          : Punctuator_Kind := None;
      Escaped        : Boolean := False;     --  an identifier with \u escapes
      Template_End   : Boolean := False;     --  a template part that closes it (`)
   end record;

   subtype Text is Byte_Array
   with Dynamic_Predicate => Text'First = 1 and then Text'Last <= Max_Source;

   --  S (First .. Last) spells P.
   function Spells (S : Text; First : Positive; P : Real_Punctuator) return Boolean is
     (Spelling (P)'Length <= S'Last and then First - 1 <= S'Last - Spelling (P)'Length
      and then (for all K in Spelling (P)'Range =>
                  S (First + K - 1) = Byte (Character'Pos (Spelling (P) (K)))));

   --  The code point at S (I), when the bytes there are well formed.
   function Point_At (S : Text; I : Positive) return Scalar
   with Pre  => Form_Length (S, I) > 0,
        Post => Length_Of (Point_At'Result) = Form_Length (S, I) and then Encodes (S, I, Point_At'Result);

   --  S (I) begins a code point (it is not a continuation byte).
   function Starts (S : Text; I : Positive) return Boolean is
     (I in S'Range and then S (I) not in 16#80# .. 16#BF#);

   --  S (First .. Last) is an identifier with no escape: an
   --  IdentifierStartChar, then IdentifierPartChars, and the longest such:
   --  what follows is not one, nor a backslash (an escape would continue it),
   --  unless what follows is no code point at all (a stray continuation byte).
   function Plain_Identifier (S : Text; First, Last : Positive) return Boolean is
     (First <= Last and then Last <= S'Last
      and then Form_Length (S, First) > 0 and then Is_Identifier_Start (Point_At (S, First))
      and then (for all I in First .. Last =>
                  (if Starts (S, I)
                   then Form_Length (S, I) > 0 and then Form_Length (S, I) - 1 <= Last - I
                        and then Is_Identifier_Part (Point_At (S, I))))
      and then (Last = S'Last
                or else not Starts (S, Last + 1)   --  ill-formed text follows: the lexer refuses it
                or else (S (Last + 1) /= Character'Pos ('\')
                         and then (Form_Length (S, Last + 1) = 0
                                   or else not Is_Identifier_Part (Point_At (S, Last + 1))))))
   with Ghost;

   --  The token at or after Pos (1 for the start), and where the next one
   --  is to be looked for.
   procedure Next
     (S        : Text;
      Pos      : Positive;
      G        : Goal;
      T        : out Token;
      Next_Pos : out Positive)
   with Pre  => Pos <= S'Last + 1,
        Post => Next_Pos in Pos .. S'Last + 1
                and then (if T.Kind /= End_Of_Input then Next_Pos > Pos)
                and then T.First >= Pos
                and then (if T.Kind = End_Of_Input then T.Last = T.First - 1 and then Next_Pos = S'Last + 1
                          else T.First <= T.Last and then T.Last < Next_Pos)
                and then (if T.Kind = Punctuator
                          then T.Punct in Real_Punctuator and then Spells (S, T.First, T.Punct)
                               and then T.Last = T.First + Spelling (T.Punct)'Length - 1
                               and then Longest (S, T.First, T.Punct, G))
                and then (if T.Kind = Identifier and then not T.Escaped
                          then Plain_Identifier (S, T.First, T.Last));

   --  No punctuator longer than P is spelled at First (a slash, for the
   --  regular-expression goal, is not a punctuator; ?. before a digit is ?).
   function Longest (S : Text; First : Positive; P : Real_Punctuator; G : Goal) return Boolean is
     (for all Q in Real_Punctuator =>
        (if Spelling (Q)'Length > Spelling (P)'Length and then Spells (S, First, Q)
         then (Q = Question_Dot and then First + 2 <= S'Last and then S (First + 2) in 16#30# .. 16#39#)
              or else (G = Reg_Exp and then Q in Slash | Slash_Assign)));

end Interpres.Lexer;
