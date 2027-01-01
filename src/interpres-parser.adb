package body Interpres.Parser with SPARK_Mode is

   procedure Parse (S : Text; T : in out Tree; Root : out Node_Id; R : out Result; Kind : Source_Kind := Script) is

      Is_Module : constant Boolean := Kind = Module;

      ---------------------------------------------------------------------
      --  The token stream: the current token, lexed at Pos for the goal
      --  last asked for, and lexed again if another is asked for.
      ---------------------------------------------------------------------

      Pos       : Positive := 1;
      Tok       : Token;
      Tok_Next  : Positive := 1;
      Have      : Boolean := False;
      Tok_Goal  : Goal := Div;
      Prev_Last : Natural := 0;      --  the last byte of the token before
      Failed    : Boolean := False;
      In_Async  : Boolean := False;  --  in an async function's body: await is an operator
      In_Gen    : Boolean := False;  --  in a generator's body: yield is

      --  Where the parse is, for the early errors of clause 15: what a
      --  function boundary resets, and what it keeps.
      In_Strict   : Boolean := False;  --  strict mode code (11.2.2)
      In_Function : Boolean := False;  --  return is allowed (a function's body)
      In_Target   : Boolean := False;  --  new.target is (a non-arrow function, a class's code)
      In_Super    : Boolean := False;  --  super.x is (a method, a class's code)
      In_Ctor     : Boolean := False;  --  super ( ) is (a derived class's constructor)
      Loops       : Natural := 0;      --  iteration statements around, in this function
      Breakables  : Natural := 0;      --  those and switch statements

      --  The labels around, in this function: Label_Base + 1 .. Label_Count.
      Max_Labels : constant := 64;
      type Label_Entry is record
         First, Last : Positive := 1;      --  the label's name
         Body_First  : Positive := 1;      --  where the statement it labels starts
         Iteration   : Boolean := False;   --  that statement is a loop (continue may name it)
      end record;
      type Label_Array is array (1 .. Max_Labels) of Label_Entry;
      Labels      : Label_Array;
      Label_Count : Natural range 0 .. Max_Labels := 0;
      Label_Base  : Natural range 0 .. Max_Labels := 0;

      --  The last function's parameters, for the getter and setter checks.
      Param_Count : Natural := 0;
      Param_Rest  : Boolean := False;

      type Context is record
         Async, Gen, Func, Target, Super, Ctor, Strict : Boolean;
         Loops, Breakables                      : Natural;
         Label_Base                             : Natural range 0 .. Max_Labels;
      end record;

      function Here return Context is
        ((In_Async, In_Gen, In_Function, In_Target, In_Super, In_Ctor, In_Strict, Loops, Breakables, Label_Base));

      procedure Back (C : Context) is
      begin
         In_Async := C.Async;
         In_Gen := C.Gen;
         In_Function := C.Func;
         In_Target := C.Target;
         In_Super := C.Super;
         In_Ctor := C.Ctor;
         In_Strict := C.Strict;
         Loops := C.Loops;
         Breakables := C.Breakables;
         Label_Base := C.Label_Base;
         if Label_Count < Label_Base then
            Label_Count := Label_Base;
         end if;
      end Back;

      --  Into a function's code (or a class field's, or a static block's,
      --  with Func False: no return there). An arrow keeps new.target and
      --  super from around it.
      procedure Enter (Func, Arrow, Method, Ctor, Async, Gen : Boolean) is
      begin
         if not Arrow then
            In_Target := True;
            In_Super := Method;
            In_Ctor := Ctor;
         end if;
         In_Function := Func;
         In_Async := Async;
         In_Gen := Gen;
         Loops := 0;
         Breakables := 0;
         Label_Base := Label_Count;
      end Enter;

      type Saved is record
         Pos       : Positive;
         Tok       : Token;
         Tok_Next  : Positive;
         Have      : Boolean;
         Tok_Goal  : Goal;
         Prev_Last : Natural;
      end record;

      function Save return Saved is ((Pos, Tok, Tok_Next, Have, Tok_Goal, Prev_Last));

      procedure Restore (V : Saved) is
      begin
         Pos := V.Pos;
         Tok := V.Tok;
         Tok_Next := V.Tok_Next;
         Have := V.Have;
         Tok_Goal := V.Tok_Goal;
         Prev_Last := V.Prev_Last;
      end Restore;

      procedure Fail (St : Parse_Status; At_Byte : Positive) is
      begin
         if not Failed then
            Failed := True;
            R := (St, At_Byte);
         end if;
      end Fail;

      procedure Look (G : Goal := Div) is
      begin
         if Pos > S'Last + 1 then
            Pos := S'Last + 1;
         end if;
         if not Have or else Tok_Goal /= G then
            Next (S, Pos, G, Tok, Tok_Next);
            Have := True;
            Tok_Goal := G;
            if Tok.Kind = Invalid then
               Fail (Bad_Token, Tok.First);
            end if;
         end if;
      end Look;

      procedure Skip is
      begin
         Prev_Last := Tok.Last;
         Pos := Tok_Next;
         Have := False;
      end Skip;

      function Is_P (K : Punctuator_Kind) return Boolean is
        (Have and then Tok.Kind = Punctuator and then Tok.Punct = K);

      function Spelled (Tk : Token; W : String) return Boolean is
        (Tk.Kind = Identifier and then not Tk.Escaped and then Tk.First <= Tk.Last and then Tk.Last <= S'Last
         and then Tk.Last - Tk.First + 1 = W'Length
         and then (for all K in 0 .. W'Length - 1 => S (Tk.First + K) = Byte (Character'Pos (W (W'First + K)))));

      function Is_W (W : String) return Boolean is (Have and then Spelled (Tok, W));

      --  12.7.2 ReservedWord: not an identifier reference (yield, let,
      --  static and await are, in sloppy code outside async functions).
      function Reserved (Tk : Token) return Boolean is
        (Tk.Kind = Interpres.Lexer.Identifier and then not Tk.Escaped
         and then (Spelled (Tk, "break")
           or else Spelled (Tk, "case")
           or else Spelled (Tk, "catch")
           or else Spelled (Tk, "class")
           or else Spelled (Tk, "const")
           or else Spelled (Tk, "continue")
           or else Spelled (Tk, "debugger")
           or else Spelled (Tk, "default")
           or else Spelled (Tk, "delete")
           or else Spelled (Tk, "do")
           or else (Is_Module and then Spelled (Tk, "await"))
           or else Spelled (Tk, "else")
           or else Spelled (Tk, "enum")
           or else Spelled (Tk, "export")
           or else Spelled (Tk, "extends")
           or else Spelled (Tk, "false")
           or else Spelled (Tk, "finally")
           or else Spelled (Tk, "for")
           or else Spelled (Tk, "function")
           or else Spelled (Tk, "if")
           or else Spelled (Tk, "import")
           or else Spelled (Tk, "in")
           or else Spelled (Tk, "instanceof")
           or else Spelled (Tk, "new")
           or else Spelled (Tk, "null")
           or else Spelled (Tk, "return")
           or else Spelled (Tk, "super")
           or else Spelled (Tk, "switch")
           or else Spelled (Tk, "this")
           or else Spelled (Tk, "throw")
           or else Spelled (Tk, "true")
           or else Spelled (Tk, "try")
           or else Spelled (Tk, "typeof")
           or else Spelled (Tk, "var")
           or else Spelled (Tk, "void")
           or else Spelled (Tk, "while")
           or else Spelled (Tk, "with")
           or else (In_Strict
                    and then (Spelled (Tk, "implements") or else Spelled (Tk, "interface")
                              or else Spelled (Tk, "let") or else Spelled (Tk, "package")
                              or else Spelled (Tk, "private") or else Spelled (Tk, "protected")
                              or else Spelled (Tk, "public") or else Spelled (Tk, "static")
                              or else Spelled (Tk, "yield")))));

      --  Annex B's literals, refused in strict code: a number written with a
      --  leading 0 and a digit (010, 08), or a string with an octal escape
      --  (\1 to \7, \0 before a digit) or \8 and \9.
      function Legacy_Literal (Tk : Token) return Boolean is
         K : Natural := Tk.First;
      begin
         if Tk.Last > S'Last or else Tk.First > Tk.Last then
            return False;
         end if;
         if Tk.Kind = Numeric then
            return Tk.Last > Tk.First and then S (Tk.First) = Character'Pos ('0')
              and then S (Tk.First + 1) in Character'Pos ('0') .. Character'Pos ('9');
         end if;
         while K < Tk.Last loop
            pragma Loop_Variant (Increases => K);
            pragma Loop_Invariant (K in Tk.First .. Tk.Last - 1);
            if S (K) = Character'Pos ('\') then
               if S (K + 1) in Character'Pos ('1') .. Character'Pos ('9') then
                  return True;
               elsif S (K + 1) = Character'Pos ('0') and then K + 2 <= Tk.Last
                 and then S (K + 2) in Character'Pos ('0') .. Character'Pos ('9')
               then
                  return True;
               end if;
               exit when K + 2 > Tk.Last;
               K := K + 2;   --  past the escaped character
            else
               K := K + 1;
            end if;
         end loop;
         return False;
      end Legacy_Literal;

      --  Expect punctuator K, and pass it.
      procedure Expect (K : Punctuator_Kind; G : Goal := Div) is
      begin
         Look (G);
         if Is_P (K) then
            Skip;
         else
            Fail (Unexpected, Tok.First);
         end if;
      end Expect;

      --  12.10: a semicolon, or where one is inserted.
      procedure Semicolon is
      begin
         Look;
         if Is_P (Semicolon) then
            Skip;
         elsif not (Is_P (Right_Brace) or else Tok.Kind = End_Of_Input or else Tok.Newline_Before) then
            Fail (Unexpected, Tok.First);
         end if;
      end Semicolon;

      ---------------------------------------------------------------------
      --  Nodes
      ---------------------------------------------------------------------

      procedure Make
        (K : Node_Kind; First : Positive; Id : out Node_Id;
         A, B, C, D : Node_Id := 0; Op : Punctuator_Kind := None; V : Variant := None; Flag : Boolean := False;
         Async, Static : Boolean := False)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         Valid_Children : constant Boolean := A <= T.Count and then B <= T.Count and then C <= T.Count
                                              and then D <= T.Count;
      begin
         Id := 0;
         if Failed then
            return;
         elsif not Valid_Children then
            Fail (Too_Large, First);   --  cannot be: children are made first
            return;
         end if;
         Add (T, (Kind => K, First => First, Last => Natural'Max (Prev_Last, First - 1), A => A, B => B, C => C,
                  D => D, Next => 0, Op => Op, Var => V, Flag => Flag, Async => Async, Static => Static,
                  Parens => False, Cover => False), Id);
         if Id = 0 then
            Fail (Too_Large, First);
         end if;
      end Make;

      --  Node N is the identifier W, as written.
      function Node_Is (N : Real_Node; W : String) return Boolean is
        (N <= T.Count and then T.Nodes (N).Kind = Interpres.AST.Identifier
         and then T.Nodes (N).First <= T.Nodes (N).Last and then T.Nodes (N).Last <= S'Last
         and then T.Nodes (N).Last - T.Nodes (N).First + 1 = W'Length
         and then (for all K in 0 .. W'Length - 1 =>
                     S (T.Nodes (N).First + K) = Byte (Character'Pos (W (W'First + K)))));

      --  Node N's text is W exactly.
      function Node_Is_Spelled (N : Real_Node; W : String) return Boolean is
        (N <= T.Count and then T.Nodes (N).First <= T.Nodes (N).Last and then T.Nodes (N).Last <= S'Last
         and then T.Nodes (N).Last - T.Nodes (N).First + 1 = W'Length
         and then (for all K in 0 .. W'Length - 1 =>
                     S (T.Nodes (N).First + K) = Byte (Character'Pos (W (W'First + K)))));

      --  Node N is the string literal 'W' or "W", with no escapes.
      function Node_Is_String (N : Real_Node; W : String) return Boolean is
        (N <= T.Count and then T.Nodes (N).Kind = Interpres.AST.String_Literal
         and then T.Nodes (N).First <= T.Nodes (N).Last and then T.Nodes (N).Last <= S'Last
         and then T.Nodes (N).Last - T.Nodes (N).First + 1 = W'Length + 2
         and then (for all K in 0 .. W'Length - 1 =>
                     S (T.Nodes (N).First + 1 + K) = Byte (Character'Pos (W (W'First + K)))));

      --  13.15.1, 8.6.1: eval and arguments, which strict code may not
      --  assign or bind.
      function Strict_Name (N : Real_Node) return Boolean is
        (In_Strict and then (Node_Is (N, "eval") or else Node_Is (N, "arguments")));

      --  A list's builder: Head, and Tail to link the next to.
      procedure Append (Head, Tail : in out Node_Id; N : Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
      begin
         if N = 0 or else Failed then
            return;
         elsif Head = 0 then
            Head := N;
         elsif Tail in 1 .. N - 1 and then N <= T.Count then
            Link (T, Tail, N);
         end if;
         Tail := N;
      end Append;

      ---------------------------------------------------------------------
      --  Expressions
      ---------------------------------------------------------------------

      procedure Assignment (Depth : Natural; No_In : Boolean; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Expression (Depth : Natural; No_In : Boolean; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Statement (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Function_Rest (Depth : Natural; First : Positive; K : Node_Kind; Name : Node_Id;
                               Id : out Node_Id; Method : Boolean := False; Async, Gen : Boolean := False;
                               Ctor : Boolean := False)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure To_Pattern (N : Node_Id; Bind : Boolean; Depth : Natural)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Class_Rest (Depth : Natural; First : Positive; K : Node_Kind; Id : out Node_Id;
                            Anonymous : Boolean := False)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Directive_Statement (Depth : Natural; Prologue : in out Boolean; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Binding (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Left_Hand_Side (Depth : Natural; Id : out Node_Id; No_Calls : Boolean := False)
      with Pre => Well_Formed (T), Post => Well_Formed (T);
      procedure Unary (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T);

      procedure Identifier_Node (Id : out Node_Id; Any_Word : Boolean := False)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First : constant Positive := Tok.First;
      begin
         Id := 0;
         if Tok.Kind = Identifier and then (Any_Word or else not Reserved (Tok)) then
            Skip;
            Make (Identifier, First, Id);
         elsif Tok.Kind = Private_Name and then Any_Word then
            Skip;
            Make (Identifier, First, Id, Flag => True);
         else
            Fail (Unexpected, Tok.First);
         end if;
      end Identifier_Node;

      --  ( arguments ) after the callee: the head of their list.
      procedure Arguments (Depth : Natural; Head : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         Tail : Node_Id := 0;
         N    : Node_Id;
      begin
         Head := 0;
         Expect (Left_Paren);
         loop
            exit when Failed;
            Look (Reg_Exp);
            exit when Is_P (Right_Paren);
            if Is_P (Ellipsis) then
               declare
                  First : constant Positive := Tok.First;
                  E     : Node_Id;
               begin
                  Skip;
                  Assignment (Depth - 1, False, E);
                  Make (Spread_Element, First, N, A => E);
               end;
            else
               Assignment (Depth - 1, False, N);
            end if;
            Append (Head, Tail, N);
            Look;
            exit when not Is_P (Comma);
            Skip;
         end loop;
         Expect (Right_Paren);
      end Arguments;

      --  A template from its first part (the current token).
      procedure Template (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First : constant Positive := Tok.First;
         Head, Tail : Node_Id := 0;
      begin
         Id := 0;
         loop
            exit when Failed;
            declare
               P_First : constant Positive := Tok.First;
               Closed  : constant Boolean := Tok.Template_End;
               E, Part : Node_Id := 0;
            begin
               Skip;
               if not Closed then
                  Expression (Depth - 1, False, E);
               end if;
               Make (Template_Part, P_First, Part, A => E, Flag => Closed);
               Append (Head, Tail, Part);
               exit when Closed;
               Look (Template_Tail);
               if Tok.Kind /= Interpres.Lexer.Template then
                  Fail (Unexpected, Tok.First);
                  return;
               end if;
            end;
         end loop;
         Make (Template_Literal, First, Id, A => Head);
      end Template;

      --  An object literal, from its {.
      --  The head of an object or class member, up to its key: the words
      --  static (in a class), async, get and set and the star of a generator,
      --  each only a modifier when a key follows it (15.4 MethodDefinition).
      procedure Member_Head
        (Depth : Natural; In_Class : Boolean; Key : out Node_Id; Kind : out Variant;
         Comp, Async, Gen, Static : out Boolean; Key_Word : out Boolean)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         function Key_Follows return Boolean is
           (not (Is_P (Colon) or else Is_P (Left_Paren) or else Is_P (Comma) or else Is_P (Right_Brace)
                 or else Is_P (Assign) or else Is_P (Semicolon)));
      begin
         Key := 0;
         Key_Word := False;
         Kind := Init;
         Comp := False;
         Async := False;
         Gen := False;
         Static := False;
         Look;
         if In_Class and then Is_W ("static") then
            declare
               Mark : constant Saved := Save;
            begin
               Skip;
               Look;
               if Key_Follows then
                  Static := True;
               else
                  Restore (Mark);
               end if;
            end;
         end if;
         Look;
         if Is_W ("async") then
            declare
               Mark : constant Saved := Save;
            begin
               Skip;
               Look;
               if Key_Follows and then not Tok.Newline_Before then
                  Async := True;
               else
                  Restore (Mark);
               end if;
            end;
         end if;
         Look;
         if Is_P (Star) then
            Skip;
            Gen := True;
         elsif not Async and then (Is_W ("get") or else Is_W ("set")) then
            declare
               Mark   : constant Saved := Save;
               Is_Get : constant Boolean := Is_W ("get");
            begin
               Skip;
               Look;
               if Key_Follows then
                  Kind := (if Is_Get then Get else Set);
               else
                  Restore (Mark);
               end if;
            end;
         end if;
         Look;
         if Is_P (Left_Bracket) then
            Skip;
            Assignment (Depth, False, Key);
            Expect (Right_Bracket);
            Comp := True;
         elsif Tok.Kind in Interpres.Lexer.Identifier | Numeric | Interpres.Lexer.String_Literal
           or else (In_Class and then Tok.Kind = Private_Name)
         then
            declare
               K_First : constant Positive := Tok.First;
               Word    : constant Boolean := Tok.Kind = Interpres.Lexer.Identifier and then Reserved (Tok);
               K_Kind  : constant Node_Kind :=
                 (case Tok.Kind is when Numeric => Number_Literal,
                                   when Interpres.Lexer.String_Literal => Interpres.AST.String_Literal,
                                   when others => Interpres.AST.Identifier);
               Is_Private : constant Boolean := Tok.Kind = Private_Name;
            begin
               Key_Word := Word;
               Skip;
               Make (K_Kind, K_First, Key, Flag => Is_Private);
            end;
         else
            Fail (Unexpected, Tok.First);
         end if;
      end Member_Head;

      procedure Object_Literal (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First      : constant Positive := Tok.First;
         Head, Tail : Node_Id := 0;
      begin
         Id := 0;
         Skip;
         loop
            exit when Failed;
            Look;
            exit when Is_P (Right_Brace);
            declare
               P_First : constant Positive := Tok.First;
               Key, Value, Prop : Node_Id := 0;
               Kind    : Variant;
               Comp, Async, Gen, Static, Word : Boolean;
            begin
               if Is_P (Ellipsis) then
                  Skip;
                  Assignment (Depth - 1, False, Value);
                  Make (Spread_Element, P_First, Prop, A => Value);
               else
                  Member_Head (Depth - 1, False, Key, Kind, Comp, Async, Gen, Static, Word);
                  exit when Failed;
                  Look;
                  if Kind in Get | Set or else Async or else Gen or else Is_P (Left_Paren) then
                     Function_Rest (Depth - 1, P_First, Function_Expression, 0, Value, Method => True,
                                    Async => Async, Gen => Gen);
                     if Kind = Init then
                        Kind := Method;
                     end if;
                  elsif Is_P (Colon) then
                     Skip;
                     Assignment (Depth - 1, False, Value);
                  elsif not Comp and then Key in 1 .. T.Count and then T.Nodes (Key).Kind = Interpres.AST.Identifier
                  then
                     Kind := Shorthand;   --  { a }, the value the key itself
                     if Word then
                        Fail (Unexpected, P_First);   --  13.2.5: an identifier reference, no keyword
                     end if;
                     if Is_P (Assign) then
                        --  { a = 1 }: only a pattern's (13.2.5 CoverInitializedName).
                        declare
                           Default : Node_Id;
                        begin
                           Skip;
                           Assignment (Depth - 1, False, Default);
                           Make (Assignment_Expression, P_First, Value, A => Key, B => Default, Op => Assign);
                        end;
                     end if;
                  else
                     Fail (Unexpected, Tok.First);
                     return;
                  end if;
                  if Kind = Get and then not Failed and then (Param_Count /= 0) then
                     Fail (Unexpected, P_First);   --  15.4.1: a getter takes nothing
                  elsif Kind = Set and then not Failed and then (Param_Count /= 1 or else Param_Rest) then
                     Fail (Unexpected, P_First);   --  a setter, one plain parameter
                  end if;
                  Make (Property, P_First, Prop, A => Key, B => Value, V => Kind, Flag => Comp);
                  if Kind = Shorthand and then Value /= 0 and then Prop in 1 .. T.Count then
                     Set_Mark (T, Prop, Cover_Mark, True);   --  until a pattern takes it
                  end if;
               end if;
               Append (Head, Tail, Prop);
            end;
            Look;
            exit when not Is_P (Comma);
            Skip;
         end loop;
         Expect (Right_Brace);
         Make (Object_Expression, First, Id, A => Head);
      end Object_Literal;

      --  An array literal, from its [.
      procedure Array_Literal (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First      : constant Positive := Tok.First;
         Head, Tail : Node_Id := 0;
      begin
         Id := 0;
         Skip;
         loop
            exit when Failed;
            Look (Reg_Exp);
            exit when Is_P (Right_Bracket);
            declare
               N : Node_Id := 0;
            begin
               if Is_P (Comma) then
                  Make (Hole, Tok.First, N);   --  an elision
               elsif Is_P (Ellipsis) then
                  declare
                     E_First : constant Positive := Tok.First;
                     E       : Node_Id;
                  begin
                     Skip;
                     Assignment (Depth - 1, False, E);
                     Make (Spread_Element, E_First, N, A => E);
                  end;
               else
                  Assignment (Depth - 1, False, N);
               end if;
               Append (Head, Tail, N);
            end;
            Look;
            exit when not Is_P (Comma);
            Skip;
         end loop;
         Expect (Right_Bracket);
         Make (Array_Expression, First, Id, A => Head);
      end Array_Literal;

      --  function [*] [name] ( ... ) { ... }, from the word function.
      procedure Function_Expr (Depth : Natural; First : Positive; Async : Boolean; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         Name : Node_Id := 0;
         Gen  : Boolean := False;
      begin
         Id := 0;
         Skip;   --  function
         Look;
         if Is_P (Star) then
            Gen := True;
            Skip;
            Look;
         end if;
         if Tok.Kind = Interpres.Lexer.Identifier then
            Identifier_Node (Name);
         end if;
         Function_Rest (Depth, First, Function_Expression, Name, Id, Async => Async, Gen => Gen);
      end Function_Expr;

      --  A binding: a name, or an array or object pattern (as its literal).
      procedure Binding (Depth : Natural; Id : out Node_Id) is
      begin
         Id := 0;
         Look;
         if Is_P (Left_Bracket) then
            Array_Literal (Depth, Id);
            To_Pattern (Id, True, Depth);
         elsif Is_P (Left_Brace) then
            Object_Literal (Depth, Id);
            To_Pattern (Id, True, Depth);
         else
            Identifier_Node (Id);
            if Id in 1 .. T.Count and then Strict_Name (Id) then
               Fail (Bad_Target, T.Nodes (Id).First);   --  8.6.1: no eval or arguments bound
            end if;
         end if;
      end Binding;

      --  13.2 PrimaryExpression.
      procedure Primary (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First : Positive;
      begin
         Id := 0;
         Look (Reg_Exp);
         First := Tok.First;
         if Failed then
            return;
         end if;
         case Tok.Kind is
            when Numeric =>
               if In_Strict and then Legacy_Literal (Tok) then
                  Fail (Unexpected, First);   --  12.9.3.1: no 010 or 08 in strict code
               end if;
               Skip;
               Make (Number_Literal, First, Id);
            when Interpres.Lexer.String_Literal =>
               if In_Strict and then Legacy_Literal (Tok) then
                  Fail (Unexpected, First);   --  12.9.4.1: no octal escapes in strict code
               end if;
               Skip;
               Make (Interpres.AST.String_Literal, First, Id);
            when Regular_Expression =>
               Skip;
               Make (Regexp_Literal, First, Id);
            when Interpres.Lexer.Template =>
               Template (Depth - 1, Id);
            when Private_Name =>
               --  13.10: #x in o, a class's brand check; nowhere else alone.
               Skip;
               Make (Private_Identifier, First, Id);
               Look;
               if not Is_W ("in") then
                  Fail (Unexpected, First);
               end if;
            when Interpres.Lexer.Identifier =>
               if Is_W ("this") then
                  Skip;
                  Make (This_Expression, First, Id);
               elsif Is_W ("null") then
                  Skip;
                  Make (Null_Literal, First, Id);
               elsif Is_W ("true") or else Is_W ("false") then
                  declare
                     V : constant Variant := (if Is_W ("true") then Is_True else Is_False);
                  begin
                     Skip;
                     Make (Boolean_Literal, First, Id, V => V);
                  end;
               elsif Is_W ("function") then
                  Function_Expr (Depth - 1, First, False, Id);
               elsif Is_W ("class") then
                  Class_Rest (Depth - 1, First, Class_Expression, Id);
               elsif Is_W ("super") then
                  Skip;
                  Look;
                  if Is_P (Left_Paren) then
                     if not In_Ctor then
                        Fail (Unexpected, First);   --  15.7.1: super ( ) only in a derived constructor
                     end if;
                  elsif Is_P (Dot) or else Is_P (Left_Bracket) then
                     if not In_Super then
                        Fail (Unexpected, First);   --  super.x only in a method
                     end if;
                  else
                     Fail (Unexpected, Tok.First);
                  end if;
                  Make (Super_Expression, First, Id);
               elsif Is_W ("import") then
                  Skip;
                  Look;
                  if Is_P (Dot) and then Is_Module then
                     --  import.meta
                     declare
                        P : Node_Id;
                     begin
                        Skip;
                        Look;
                        if not Is_W ("meta") then
                           Fail (Unexpected, Tok.First);
                           return;
                        end if;
                        Identifier_Node (P, Any_Word => True);
                        Make (Member_Expression, First, Id, A => 0, B => P, V => Dot, Flag => True);
                     end;
                  elsif Is_P (Left_Paren) then
                     --  13.3.10 ImportCall: import ( specifier [, options] [,] )
                     declare
                        Spec, Options : Node_Id := 0;
                     begin
                        Skip;
                        Assignment (Depth - 1, False, Spec);
                        Look;
                        if Is_P (Comma) then
                           Skip;
                           Look (Reg_Exp);
                           if not Is_P (Right_Paren) then
                              Assignment (Depth - 1, False, Options);
                              Look;
                              if Is_P (Comma) then
                                 Skip;
                              end if;
                           end if;
                        end if;
                        Expect (Right_Paren);
                        Make (Import_Call, First, Id, A => Spec, B => Options);
                     end;
                  else
                     Fail (Unexpected, Tok.First);
                  end if;
               elsif Is_W ("async") then
                  --  async function, async x => ..., or the identifier async.
                  declare
                     Mark : constant Saved := Save;
                  begin
                     Skip;
                     Look;
                     if Is_W ("function") and then not Tok.Newline_Before then
                        Function_Expr (Depth - 1, First, True, Id);
                        return;
                     elsif Tok.Kind = Interpres.Lexer.Identifier and then not Tok.Newline_Before
                       and then not Reserved (Tok)
                     then
                        declare
                           Param_Mark : constant Saved := Save;
                           P          : Node_Id;
                        begin
                           Skip;
                           Look;
                           if Is_P (Arrow) and then not Tok.Newline_Before then
                              Restore (Param_Mark);
                              Identifier_Node (P);
                              Make (Parameter_List, First, Id, A => P, Async => True);
                              return;
                           end if;
                        end;
                     end if;
                     Restore (Mark);
                     Identifier_Node (Id);
                  end;
               else
                  Identifier_Node (Id);
               end if;
            when Punctuator =>
               if Is_P (Left_Paren) then
                  --  A parenthesised expression, or an arrow's parameters (14.2's
                  --  cover grammar): a rest element or a trailing comma, or ( ),
                  --  can only be parameters.
                  Skip;
                  declare
                     Head, Tail : Node_Id := 0;
                     Count      : Natural := 0;
                     Params     : Boolean := False;
                     N          : Node_Id;
                  begin
                     loop
                        exit when Failed;
                        Look (Reg_Exp);
                        if Is_P (Right_Paren) then
                           Params := True;   --  ( ), or a trailing comma
                           exit;
                        elsif Is_P (Ellipsis) then
                           declare
                              R_First : constant Positive := Tok.First;
                              E       : Node_Id;
                           begin
                              Skip;
                              Look;
                              Binding (Depth - 1, E);
                              Make (Spread_Element, R_First, N, A => E);
                              Append (Head, Tail, N);
                              Params := True;
                              exit;
                           end;
                        end if;
                        Assignment (Depth - 1, False, N);
                        Append (Head, Tail, N);
                        Count := Natural'Min (Count + 1, 2);
                        Look;
                        exit when not Is_P (Comma);
                        Skip;
                     end loop;
                     Expect (Right_Paren);
                     Look;
                     if Is_P (Arrow) and then not Tok.Newline_Before then
                        Make (Parameter_List, First, Id, A => Head);   --  checked by To_Parameters
                     elsif Params then
                        Fail (Unexpected, Tok.First);   --  ( ), ( ...a ) or ( a, ) but no =>
                     elsif Count >= 2 then
                        Make (Sequence_Expression, First, Id, A => Head);
                        if Id in 1 .. T.Count then
                           Set_Mark (T, Id, Parens_Mark, True);
                        end if;
                     else
                        Id := Head;
                        if Id in 1 .. T.Count then
                           Set_Mark (T, Id, Parens_Mark, True);
                        end if;
                     end if;
                  end;
               elsif Is_P (Left_Bracket) then
                  Array_Literal (Depth - 1, Id);
               elsif Is_P (Left_Brace) then
                  Object_Literal (Depth - 1, Id);
               else
                  Fail (Unexpected, First);
               end if;
            when others =>
               Fail (Unexpected, First);
         end case;
      end Primary;

      --  13.3 LeftHandSideExpression: new, calls, members, templates.
      --  No_Calls: a MemberExpression only (13.3), as the callee of new.
      procedure Left_Hand_Side (Depth : Natural; Id : out Node_Id; No_Calls : Boolean := False) is
         First : Positive;
         Optional_Seen : Boolean := False;   --  the chain has a ?. in it
      begin
         Id := 0;
         if Depth = 0 then
            Look;
            Fail (Too_Deep, Tok.First);
            return;
         end if;
         Look (Reg_Exp);
         First := Tok.First;
         if Is_W ("new") then
            Skip;
            declare
               Callee : Node_Id;
               Args   : Node_Id := 0;
            begin
               Look (Reg_Exp);
               if Is_P (Dot) then
                  --  new.target
                  Skip;
                  Look;
                  Identifier_Node (Callee, Any_Word => True);
                  if Callee not in 1 .. T.Count or else not Node_Is (Callee, "target") then
                     Fail (Unexpected, First);
                  elsif not In_Target then
                     Fail (Unexpected, First);   --  15.1.1: new.target only in a function
                  end if;
                  Make (Member_Expression, First, Id, A => 0, B => Callee, V => Dot);
                  return;
               end if;
               --  The callee: a member chain, without calls.
               Left_Hand_Side_Member :
               declare
                  Base : Node_Id;
               begin
                  if Is_W ("new") then
                     Left_Hand_Side (Depth - 1, Base, No_Calls => True);   --  new new X () ()
                  else
                     Primary (Depth - 1, Base);
                  end if;
                  loop
                     exit when Failed;
                     Look;
                     if Is_P (Dot) then
                        Skip;
                        Look;
                        declare
                           P : Node_Id;
                        begin
                           Identifier_Node (P, Any_Word => True);
                           Make (Member_Expression, First, Base, A => Base, B => P, V => Dot);
                        end;
                     elsif Is_P (Left_Bracket) then
                        Skip;
                        declare
                           P : Node_Id;
                        begin
                           Expression (Depth - 1, False, P);
                           Expect (Right_Bracket);
                           Make (Member_Expression, First, Base, A => Base, B => P, V => Computed);
                        end;
                     elsif Tok.Kind = Interpres.Lexer.Template then
                        declare
                           Tpl : Node_Id;
                        begin
                           Template (Depth - 1, Tpl);
                           Make (Tagged_Template, First, Base, A => Base, B => Tpl);
                        end;
                     else
                        exit;
                     end if;
                  end loop;
                  Callee := Base;
               end Left_Hand_Side_Member;
               Look;
               if Is_P (Left_Paren) then
                  Arguments (Depth - 1, Args);
                  Make (New_Expression, First, Id, A => Callee, B => Args, Flag => True);
               else
                  Make (New_Expression, First, Id, A => Callee);
                  return;   --  13.3: new X with no arguments takes no chain after it
               end if;
            end;
         else
            Primary (Depth - 1, Id);
         end if;
         --  The chain after it.
         loop
            exit when Failed;
            Look;
            exit when No_Calls and then (Is_P (Left_Paren) or else Tok.Kind = Interpres.Lexer.Template);
            if No_Calls and then Is_P (Question_Dot) then
               Fail (Unexpected, Tok.First);   --  new a?.b ( )
               return;
            end if;
            if Is_P (Question_Dot) then
               Optional_Seen := True;
            end if;
            if Is_P (Dot) or else Is_P (Question_Dot) then
               declare
                  Opt : constant Boolean := Is_P (Question_Dot);
                  P   : Node_Id;
               begin
                  Skip;
                  Look;
                  if Opt and then Is_P (Left_Paren) then
                     Arguments (Depth - 1, P);
                     Make (Call_Expression, First, Id, A => Id, B => P, V => Optional);
                  elsif Opt and then Is_P (Left_Bracket) then
                     Skip;
                     Expression (Depth - 1, False, P);
                     Expect (Right_Bracket);
                     Make (Member_Expression, First, Id, A => Id, B => P, V => Computed, Flag => True);
                  else
                     Identifier_Node (P, Any_Word => True);
                     Make (Member_Expression, First, Id, A => Id, B => P, V => Dot, Flag => Opt);
                  end if;
               end;
            elsif Is_P (Left_Bracket) then
               Skip;
               declare
                  P : Node_Id;
               begin
                  Expression (Depth - 1, False, P);
                  Expect (Right_Bracket);
                  Make (Member_Expression, First, Id, A => Id, B => P, V => Computed);
               end;
            elsif Is_P (Left_Paren) then
               declare
                  Args : Node_Id;
               begin
                  Arguments (Depth - 1, Args);
                  Make (Call_Expression, First, Id, A => Id, B => Args);
               end;
            elsif Tok.Kind = Interpres.Lexer.Template then
               if Optional_Seen then
                  Fail (Unexpected, Tok.First);   --  13.3.1.1: a?.b `c`
                  return;
               end if;
               declare
                  Tpl : Node_Id;
               begin
                  Template (Depth - 1, Tpl);
                  Make (Tagged_Template, First, Id, A => Id, B => Tpl);
               end;
            else
               exit;
            end if;
         end loop;
      end Left_Hand_Side;

      --  The names at A_First .. A_Last and B_First .. B_Last are spelled the same.
      function Same_Name (A_First, A_Last, B_First, B_Last : Positive) return Boolean is
        (A_First <= A_Last and then B_First <= B_Last and then A_Last <= S'Last and then B_Last <= S'Last
         and then A_Last - A_First = B_Last - B_First
         and then (for all K in 0 .. A_Last - A_First => S (A_First + K) = S (B_First + K)));

      --  N is in an optional chain (13.3.9): a ?. in its object chain, up to
      --  a parenthesis.
      function In_Chain (N : Real_Node) return Boolean is
         K : Node_Id := N;
      begin
         while K in 1 .. T.Count loop
            if (T.Nodes (K).Kind = Member_Expression and then T.Nodes (K).Flag)
              or else (T.Nodes (K).Kind = Call_Expression and then T.Nodes (K).Var = Optional)
            then
               return True;
            end if;
            exit when T.Nodes (K).Kind not in Member_Expression | Call_Expression;
            exit when T.Nodes (K).A not in 1 .. K - 1;
            K := T.Nodes (K).A;
            exit when T.Nodes (K).Parens;
         end loop;
         return False;
      end In_Chain;

      --  13.15.1: a simple assignment target.
      function Is_Target (N : Node_Id) return Boolean is
        (N in 1 .. T.Count
         and then ((T.Nodes (N).Kind = Interpres.AST.Identifier and then not Strict_Name (N))
                   or else (T.Nodes (N).Kind = Member_Expression and then T.Nodes (N).A /= 0
                            and then not In_Chain (N))));

      --  13.15.5 and 8.6: N as an assignment pattern (Bind False) or a
      --  binding pattern; what a pattern takes as one is no longer a cover.
      procedure To_Pattern (N : Node_Id; Bind : Boolean; Depth : Natural) is
         procedure Element (E : Node_Id) is
         begin
            if E in 1 .. T.Count and then T.Nodes (E).Kind = Assignment_Expression
              and then T.Nodes (E).Op = Assign and then not T.Nodes (E).Parens
            then
               To_Pattern (T.Nodes (E).A, Bind, Depth - 1);   --  a target with a default
            else
               To_Pattern (E, Bind, Depth - 1);
            end if;
         end Element;
         K : Node_Id;
      begin
         if Failed then
            return;
         end if;
         if N not in 1 .. T.Count or else Depth = 0 then
            Fail ((if Depth = 0 then Too_Deep else Bad_Target), (if N in 1 .. T.Count then T.Nodes (N).First else 1));
            return;
         end if;
         case T.Nodes (N).Kind is
            when Interpres.AST.Identifier =>
               if (Bind and then T.Nodes (N).Parens) or else Strict_Name (N) then
                  Fail (Bad_Target, T.Nodes (N).First);
               end if;
            when Member_Expression =>
               if Bind or else not Is_Target (N) then
                  Fail (Bad_Target, T.Nodes (N).First);
               end if;
            when Array_Expression | Object_Expression =>
               if T.Nodes (N).Parens then
                  Fail (Bad_Target, T.Nodes (N).First);
                  return;
               end if;
               K := T.Nodes (N).A;
               while K in 1 .. T.Count and then not Failed loop
                  case T.Nodes (K).Kind is
                     when Hole =>
                        null;
                     when Spread_Element =>
                        --  A rest element: the last, a target with no default
                        --  (and in an object, no pattern).
                        if T.Nodes (K).Next /= 0
                          or else (T.Nodes (N).Kind = Object_Expression
                                   and then T.Nodes (K).A in 1 .. T.Count
                                   and then T.Nodes (T.Nodes (K).A).Kind in Array_Expression | Object_Expression)
                        then
                           Fail (Bad_Target, T.Nodes (K).First);
                        else
                           To_Pattern (T.Nodes (K).A, Bind, Depth - 1);
                        end if;
                     when Property =>
                        case T.Nodes (K).Var is
                           when Shorthand =>
                              Set_Mark (T, K, Cover_Mark, False);
                           when Init =>
                              Element (T.Nodes (K).B);
                           when others =>
                              Fail (Bad_Target, T.Nodes (K).First);   --  a method is no target
                        end case;
                     when others =>
                        Element (K);
                  end case;
                  exit when T.Nodes (K).Next <= K;
                  K := T.Nodes (K).Next;
               end loop;
            when others =>
               Fail (Bad_Target, T.Nodes (N).First);
         end case;
      end To_Pattern;

      --  An arrow's parameters, written as an expression (14.2's cover):
      --  each a binding, with a default, and a rest one last.
      procedure Check_Parameters (Head : Node_Id; First : Positive)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         K : Node_Id := Head;
      begin
         while K in 1 .. T.Count and then not Failed loop
            if T.Nodes (K).Kind = Spread_Element then
               if T.Nodes (K).Next /= 0 then
                  Fail (Bad_Target, T.Nodes (K).First);
               else
                  To_Pattern (T.Nodes (K).A, True, Max_Depth);
               end if;
            elsif T.Nodes (K).Kind = Assignment_Expression and then T.Nodes (K).Op = Assign
              and then not T.Nodes (K).Parens
            then
               To_Pattern (T.Nodes (K).A, True, Max_Depth);
            else
               To_Pattern (K, True, Max_Depth);
            end if;
            exit when T.Nodes (K).Next <= K;
            K := T.Nodes (K).Next;
         end loop;
         if Head not in 0 .. T.Count then
            Fail (Bad_Target, First);
         end if;
      end Check_Parameters;

      --  13.4, 13.5: update and unary expressions.
      procedure Unary (Depth : Natural; Id : out Node_Id) is
         First : Positive;
      begin
         Id := 0;
         if Depth = 0 then
            Look;
            Fail (Too_Deep, Tok.First);
            return;
         end if;
         Look (Reg_Exp);
         First := Tok.First;
         if In_Async and then Is_W ("await") then
            declare
               E : Node_Id;
            begin
               Skip;
               Unary (Depth - 1, E);
               Make (Await_Expression, First, Id, A => E);
            end;
         elsif Is_P (Plus_Plus) or else Is_P (Minus_Minus) then
            declare
               Op : constant Punctuator_Kind := Tok.Punct;
               E  : Node_Id;
            begin
               Skip;
               Unary (Depth - 1, E);
               if not Failed and then not Is_Target (E) then
                  Fail (Bad_Target, First);
               end if;
               Make (Update_Expression, First, Id, A => E, Op => Op, V => Prefix);
            end;
         elsif Is_P (Plus) or else Is_P (Minus) or else Is_P (Bang) or else Is_P (Tilde)
           or else Is_W ("typeof") or else Is_W ("void") or else Is_W ("delete")
         then
            declare
               Op : constant Punctuator_Kind := (if Tok.Kind = Punctuator then Tok.Punct else None);
               Word : constant Variant :=
                 (if Is_W ("typeof") then Get elsif Is_W ("void") then Set elsif Is_W ("delete") then Init else None);
               E  : Node_Id;
            begin
               Skip;
               Unary (Depth - 1, E);
               if Word = Init and then In_Strict and then E in 1 .. T.Count
                 and then T.Nodes (E).Kind = Interpres.AST.Identifier
               then
                  Fail (Unexpected, First);   --  13.5.1.1: delete x, in strict code
               end if;
               --  Op names the punctuator; a keyword operator is in Var (typeof: Get,
               --  void: Set, delete: Init).
               Make (Unary_Expression, First, Id, A => E, Op => Op, V => Word);
            end;
         else
            Left_Hand_Side (Depth - 1, Id);
            Look;
            if (Is_P (Plus_Plus) or else Is_P (Minus_Minus)) and then not Tok.Newline_Before then
               if not Is_Target (Id) then
                  Fail (Bad_Target, Tok.First);
               end if;
               declare
                  Op : constant Punctuator_Kind := Tok.Punct;
               begin
                  Skip;
                  Make (Update_Expression, First, Id, A => Id, Op => Op, V => Postfix);
               end;
            end if;
         end if;
      end Unary;

      --  13.6 to 13.13: binary operators, by precedence (higher binds tighter).
      function Precedence (No_In : Boolean) return Natural is
        (if not Have then 0
         elsif Tok.Kind = Punctuator then
           (case Tok.Punct is
               when Question_Question => 1,
               when Or_Or => 2, when And_And => 3, when Bar => 4, when Caret => 5, when Ampersand => 6,
               when Equal | Not_Equal | Strict_Equal | Strict_Not_Equal => 7,
               when Less | Greater | Less_Equal | Greater_Equal => 8,
               when Shift_Left | Shift_Right | Shift_Right_Unsigned => 9,
               when Plus | Minus => 10,
               when Star | Slash | Percent => 11,
               when Star_Star => 12,
               when others => 0)
         elsif Is_W ("instanceof") or else (Is_W ("in") and then not No_In) then 8
         else 0);

      procedure Binary (Depth : Natural; Min : Positive; No_In : Boolean; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First : Positive;
      begin
         Id := 0;
         if Depth = 0 then
            Look;
            Fail (Too_Deep, Tok.First);
            return;
         end if;
         Look (Reg_Exp);
         First := Tok.First;
         Unary (Depth - 1, Id);
         loop
            exit when Failed;
            Look;
            declare
               P : constant Natural := Precedence (No_In);
            begin
               exit when P < Min;
               declare
                  Op   : constant Punctuator_Kind := (if Tok.Kind = Punctuator then Tok.Punct else None);
                  Word : constant Variant := (if Is_W ("in") then Set elsif Is_W ("instanceof") then Get else None);
                  Rhs  : Node_Id;
               begin
                  Skip;
                  --  ** is right-associative; the others left.
                  Binary (Depth - 1, (if Op = Star_Star then P else P + 1), No_In, Rhs);
                  Make ((if Op in Or_Or | And_And | Question_Question then Logical_Expression else Binary_Expression),
                        First, Id, A => Id, B => Rhs, Op => Op, V => Word);
               end;
            end;
         end loop;
      end Binary;

      --  The parameters of an arrow, from the expression parsed before its
      --  => (14.2's cover grammar): Identifier, a sequence of them, with
      --  defaults, or a Parameter_List already.
      procedure To_Parameters (E : Node_Id; First : Positive; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
      begin
         Id := 0;
         if E not in 1 .. T.Count then
            Fail (Bad_Target, First);
         elsif T.Nodes (E).Kind = Parameter_List then
            Id := E;
            Check_Parameters (T.Nodes (E).A, First);
         elsif T.Nodes (E).Kind = Interpres.AST.Identifier and then not T.Nodes (E).Parens then
            Make (Parameter_List, First, Id, A => E);
         else
            Fail (Bad_Target, First);
         end if;
      end To_Parameters;

      --  13.15 AssignmentExpression: arrows, conditionals and assignments.
      procedure Assignment (Depth : Natural; No_In : Boolean; Id : out Node_Id) is
         First : Positive;
      begin
         Id := 0;
         if Depth = 0 then
            Look;
            Fail (Too_Deep, Tok.First);
            return;
         end if;
         Look (Reg_Exp);
         First := Tok.First;
         --  15.5 YieldExpression, in a generator.
         if In_Gen and then Is_W ("yield") then
            declare
               Arg      : Node_Id := 0;
               Delegate : Boolean := False;
            begin
               Skip;
               Look (Reg_Exp);
               if not Tok.Newline_Before then
                  if Is_P (Star) then
                     Delegate := True;
                     Skip;
                     Assignment (Depth - 1, No_In, Arg);
                  elsif not (Is_P (Right_Paren) or else Is_P (Right_Bracket) or else Is_P (Right_Brace)
                             or else Is_P (Comma) or else Is_P (Semicolon) or else Is_P (Colon)
                             or else Tok.Kind = End_Of_Input or else (Is_W ("in") and then No_In))
                  then
                     Assignment (Depth - 1, No_In, Arg);
                  end if;
               end if;
               Make (Yield_Expression, First, Id, A => Arg, Flag => Delegate);
            end;
            return;
         end if;
         Binary (Depth - 1, 1, No_In, Id);
         Look;
         if Is_P (Arrow) and then not Tok.Newline_Before then
            declare
               Params, Body_Node : Node_Id;
               Async             : Boolean := False;
               Outer             : constant Context := Here;
            begin
               --  async ( ... ) =>: parsed as a call of async.
               if Id in 1 .. T.Count and then T.Nodes (Id).Kind = Call_Expression
                 and then T.Nodes (Id).A in 1 .. T.Count
                 and then Node_Is (T.Nodes (Id).A, "async")
               then
                  Check_Parameters (T.Nodes (Id).B, First);
                  Make (Parameter_List, First, Params, A => T.Nodes (Id).B, Async => True);
                  Async := True;
               else
                  To_Parameters (Id, First, Params);
                  Async := Params in 1 .. T.Count and then T.Nodes (Params).Async;
               end if;
               Skip;
               Look;
               if Is_P (Left_Brace) then
                  Function_Rest (Depth - 1, First, Arrow_Function, 0, Id, Async => Async);
                  if Id in 1 .. T.Count and then Params <= T.Count then
                     Set_B (T, Id, (if Params < Id then Params else 0));
                  end if;
                  return;
               end if;
               Enter (True, True, False, False, Async, False);
               Assignment (Depth - 1, No_In, Body_Node);
               Back (Outer);
               Make (Arrow_Function, First, Id, B => Params, C => Body_Node, Async => Async);
            end;
            return;
         end if;
         if Is_P (Question) then
            declare
               Yes, No : Node_Id;
            begin
               Skip;
               Assignment (Depth - 1, False, Yes);
               Expect (Colon, Reg_Exp);
               Assignment (Depth - 1, No_In, No);
               Make (Conditional_Expression, First, Id, A => Id, B => Yes, C => No);
            end;
            return;
         end if;
         if Tok.Kind = Punctuator
           and then Tok.Punct in Assign | Plus_Assign | Minus_Assign | Star_Assign | Percent_Assign
                                 | Star_Star_Assign | Shift_Left_Assign | Shift_Right_Assign
                                 | Shift_Right_Unsigned_Assign | Ampersand_Assign | Bar_Assign | Caret_Assign
                                 | And_And_Assign | Or_Or_Assign | Question_Question_Assign | Slash_Assign
         then
            declare
               Op  : constant Punctuator_Kind := Tok.Punct;
               Rhs : Node_Id;
            begin
               if Op = Assign and then Id in 1 .. T.Count
                 and then T.Nodes (Id).Kind in Array_Expression | Object_Expression
               then
                  To_Pattern (Id, False, Max_Depth);
               elsif not Is_Target (Id) then
                  Fail (Bad_Target, First);
               end if;
               Skip;
               Assignment (Depth - 1, No_In, Rhs);
               Make (Assignment_Expression, First, Id, A => Id, B => Rhs, Op => Op);
            end;
         end if;
      end Assignment;

      --  Expression: assignments separated by commas.
      procedure Expression (Depth : Natural; No_In : Boolean; Id : out Node_Id) is
         First      : Positive;
         Head, Tail : Node_Id := 0;
         Count      : Natural := 0;
         N          : Node_Id;
      begin
         Id := 0;
         if Depth = 0 then
            Look;
            Fail (Too_Deep, Tok.First);
            return;
         end if;
         Look (Reg_Exp);
         First := Tok.First;
         loop
            exit when Failed;
            Assignment (Depth - 1, No_In, N);
            Append (Head, Tail, N);
            Count := Natural'Min (Count + 1, 2);
            Look;
            exit when not Is_P (Comma);
            Skip;
         end loop;
         if Count >= 2 then
            Make (Sequence_Expression, First, Id, A => Head);
         else
            Id := Head;
         end if;
      end Expression;

      ---------------------------------------------------------------------
      --  Functions
      ---------------------------------------------------------------------

      --  { statements } into a Block; Head is its first.
      procedure Block_Body (Depth : Natural; Id : out Node_Id; Function_Body : Boolean := False)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First      : Positive;
         Head, Tail : Node_Id := 0;
         N          : Node_Id;
         Prologue   : Boolean := Function_Body;
      begin
         Id := 0;
         Look;
         First := Tok.First;
         Expect (Left_Brace);
         loop
            exit when Failed;
            Look (Reg_Exp);
            exit when Is_P (Right_Brace) or else Tok.Kind = End_Of_Input;
            Directive_Statement (Depth - 1, Prologue, N);
            Append (Head, Tail, N);
         end loop;
         Expect (Right_Brace, Reg_Exp);
         Make (Block, First, Id, A => Head);
      end Block_Body;

      --  ( parameters ) { body } after a function's name (or an arrow's
      --  parameters already read: then only the body).
      --  15.7 ClassTail, from the word class: [name] [extends E] { members }.
      --  Class code is strict, and fields and static blocks are not functions,
      --  so their await and yield are those of no function.
      --  15.7.1: the private names a class's members declare (each once, but
      --  for a getter and setter pair alike in staticness, and never
      --  #constructor), against every private reference made in its body
      --  from Body_Start on: what they name is resolved (Static, on the
      --  reference). What no class resolves is refused at the end.
      procedure Resolve_Private (Head : Node_Id; Body_Start : Natural)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         function Private_Key (M : Node_Id) return Node_Id is
           (if M in 1 .. T.Count and then T.Nodes (M).Kind in Method_Definition | Field_Definition
              and then T.Nodes (M).A in 1 .. T.Count
              and then T.Nodes (T.Nodes (M).A).Kind = Interpres.AST.Identifier
              and then T.Nodes (T.Nodes (M).A).Flag
            then T.Nodes (M).A else 0);
         M, J : Node_Id;
      begin
         M := Head;
         while M in 1 .. T.Count and then not Failed loop
            declare
               Key : constant Node_Id := Private_Key (M);
            begin
               if Key /= 0 then
                  if Node_Is_Spelled (Key, "#constructor") then
                     Fail (Unexpected, T.Nodes (Key).First);
                  end if;
                  --  A duplicate among the members before it.
                  J := Head;
                  while J in 1 .. T.Count and then J /= M and then not Failed loop
                     declare
                        Other : constant Node_Id := Private_Key (J);
                     begin
                        if Other /= 0
                          and then Same_Name (T.Nodes (Other).First, Natural'Max (T.Nodes (Other).Last, 1),
                                              T.Nodes (Key).First, Natural'Max (T.Nodes (Key).Last, 1))
                          and then not (T.Nodes (J).Kind = Method_Definition
                                        and then T.Nodes (M).Kind = Method_Definition
                                        and then T.Nodes (J).Static = T.Nodes (M).Static
                                        and then ((T.Nodes (J).Var = Get and then T.Nodes (M).Var = Set)
                                                  or else (T.Nodes (J).Var = Set and then T.Nodes (M).Var = Get)))
                        then
                           Fail (Unexpected, T.Nodes (Key).First);
                        end if;
                     end;
                     exit when T.Nodes (J).Next <= J;
                     J := T.Nodes (J).Next;
                  end loop;
                  --  Every reference to it in the body.
                  for R in Natural'Max (Body_Start, 1) .. T.Count loop
                     if T.Nodes (R).Kind in Interpres.AST.Identifier | Private_Identifier
                       and then (T.Nodes (R).Flag or else T.Nodes (R).Kind = Private_Identifier)
                       and then not T.Nodes (R).Static
                       and then Same_Name (T.Nodes (R).First, Natural'Max (T.Nodes (R).Last, 1),
                                           T.Nodes (Key).First, Natural'Max (T.Nodes (Key).Last, 1))
                     then
                        Set_Mark (T, R, Static_Mark, True);
                     end if;
                  end loop;
               end if;
            end;
            exit when T.Nodes (M).Next <= M;
            M := T.Nodes (M).Next;
         end loop;
      end Resolve_Private;

      --  Anonymous: a declaration may leave its name out (export default).
      procedure Class_Rest (Depth : Natural; First : Positive; K : Node_Kind; Id : out Node_Id;
                            Anonymous : Boolean := False) is
         Name, Super    : Node_Id := 0;
         Head, Tail     : Node_Id := 0;
         Outer          : constant Context := Here;
         Ctors          : Natural range 0 .. 2 := 0;
         Body_Start     : Natural := 0;   --  the first node made in the body
      begin
         Id := 0;
         if Depth = 0 then
            Fail (Too_Deep, First);
            return;
         end if;
         Skip;   --  class
         In_Strict := True;   --  11.2.2: all of a class is strict, its name too
         Look;
         if Tok.Kind = Interpres.Lexer.Identifier and then not Is_W ("extends") then
            Identifier_Node (Name);
         elsif K = Class_Declaration and then not Anonymous then
            Fail (Unexpected, Tok.First);   --  15.7: a class declaration has a name
         end if;
         Look;
         if Is_W ("extends") then
            Skip;
            Left_Hand_Side (Depth - 1, Super);
         end if;
         Expect (Left_Brace);
         Body_Start := T.Count + 1;
         loop
            exit when Failed;
            Look;
            exit when Is_P (Right_Brace);
            if Is_P (Semicolon) then
               Skip;
            else
               declare
                  M_First : constant Positive := Tok.First;
                  Key, Value, Member : Node_Id := 0;
                  Kind    : Variant;
                  Comp, Async, Gen, Static, Word : Boolean;
               begin
                  --  static { ... }
                  if Is_W ("static") then
                     declare
                        Mark : constant Saved := Save;
                     begin
                        Skip;
                        Look;
                        if Is_P (Left_Brace) then
                           Enter (False, False, True, False, False, False);
                           Block_Body (Depth - 1, Value);
                           Back (Outer);
                           Make (Static_Block, M_First, Member, A => (if Value in 1 .. T.Count
                                                                      then T.Nodes (Value).A else 0));
                        else
                           Restore (Mark);
                        end if;
                     end;
                  end if;
                  if Member = 0 then
                     Member_Head (Depth - 1, True, Key, Kind, Comp, Async, Gen, Static, Word);
                     exit when Failed;
                     Look;
                     if Kind in Get | Set or else Async or else Gen or else Is_P (Left_Paren) then
                        declare
                           Named_Ctor : constant Boolean :=
                             not Comp and then not Static and then Key in 1 .. T.Count
                             and then (Node_Is (Key, "constructor") or else Node_Is_String (Key, "constructor"));
                        begin
                           --  15.7.1: one constructor, a plain method.
                           if Named_Ctor and then (Kind /= Init or else Async or else Gen) then
                              Fail (Unexpected, M_First);
                           elsif Named_Ctor then
                              if Ctors = 1 then
                                 Fail (Unexpected, M_First);
                              else
                                 Ctors := 1;
                              end if;
                           end if;
                           Function_Rest (Depth - 1, M_First, Function_Expression, 0, Value, Method => True,
                                          Async => Async, Gen => Gen, Ctor => Named_Ctor and then Super /= 0);
                           if Kind = Get and then not Failed and then Param_Count /= 0 then
                              Fail (Unexpected, M_First);
                           elsif Kind = Set and then not Failed and then (Param_Count /= 1 or else Param_Rest) then
                              Fail (Unexpected, M_First);
                           end if;
                           if Kind = Init then
                              Kind := (if Named_Ctor then Init else Interpres.AST.Method);
                           end if;
                        end;
                        Make (Method_Definition, M_First, Member, A => Key, B => Value, V => Kind, Flag => Comp,
                              Static => Static);
                     else
                        if not Comp and then Key in 1 .. T.Count
                          and then (Node_Is (Key, "constructor") or else Node_Is_String (Key, "constructor"))
                        then
                           Fail (Unexpected, M_First);   --  no field named constructor
                        end if;
                        if Is_P (Assign) then
                           Skip;
                           Enter (False, False, True, False, False, False);
                           Assignment (Depth - 1, False, Value);
                           Back (Outer);
                        end if;
                        Semicolon;
                        Make (Field_Definition, M_First, Member, A => Key, B => Value, Flag => Comp,
                              Static => Static);
                     end if;
                  end if;
                  Append (Head, Tail, Member);
               end;
            end if;
         end loop;
         Expect (Right_Brace);
         Back (Outer);
         Resolve_Private (Head, Body_Start);
         Make (K, First, Id, A => Name, B => Super, C => Head);
      end Class_Rest;

      procedure Function_Rest (Depth : Natural; First : Positive; K : Node_Kind; Name : Node_Id;
                               Id : out Node_Id; Method : Boolean := False; Async, Gen : Boolean := False;
                               Ctor : Boolean := False)
      is
         Params, Body_Node : Node_Id := 0;
         Head, Tail        : Node_Id := 0;
         Outer             : constant Context := Here;
         Count             : Natural := 0;
         Rest              : Boolean := False;
      begin
         Id := 0;
         if Depth = 0 then
            Fail (Too_Deep, First);
            return;
         end if;
         Enter (True, K = Arrow_Function, Method, Ctor, Async, Gen);
         if K /= Arrow_Function then
            Look;
            declare
               P_First : constant Positive := Tok.First;
            begin
               Expect (Left_Paren);
               loop
                  exit when Failed;
                  Look;
                  exit when Is_P (Right_Paren);
                  declare
                     N, E, D : Node_Id := 0;
                     N_First : constant Positive := Tok.First;
                  begin
                     if Is_P (Ellipsis) then
                        Skip;
                        Look;
                        Binding (Depth - 1, E);
                        Make (Spread_Element, N_First, N, A => E);
                        Rest := True;
                     else
                        Binding (Depth - 1, E);
                        Look;
                        if Is_P (Assign) then
                           Skip;
                           Assignment (Depth - 1, False, D);
                           Make (Assignment_Expression, N_First, N, A => E, B => D, Op => Assign);
                        else
                           N := E;
                        end if;
                     end if;
                     Append (Head, Tail, N);
                     Count := Natural'Min (Count + 1, 2);
                  end;
                  exit when Rest;   --  a rest parameter is the last, with no comma after it
                  Look;
                  exit when not Is_P (Comma);
                  Skip;
               end loop;
               Expect (Right_Paren);
               Make (Parameter_List, P_First, Params, A => Head);
            end;
         end if;
         Block_Body (Depth - 1, Body_Node, Function_Body => True);
         Back (Outer);
         Param_Count := Count;
         Param_Rest := Rest;
         Make (K, First, Id, A => Name, B => Params, C => Body_Node,
               V => (if Method then Interpres.AST.Method else None), Flag => Gen, Async => Async);
      end Function_Rest;

      ---------------------------------------------------------------------
      --  Statements
      ---------------------------------------------------------------------

      --  var, let or const and its declarators (No_In inside a for's head).
      procedure Declarations (Depth : Natural; No_In : Boolean; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First      : constant Positive := Tok.First;
         Kind       : constant Variant := (if Is_W ("var") then Var elsif Is_W ("let") then Let else Const);
         Head, Tail : Node_Id := 0;
      begin
         Id := 0;
         Skip;
         loop
            exit when Failed;
            Look;
            declare
               D_First       : constant Positive := Tok.First;
               Name, Init, D : Node_Id := 0;
            begin
               Binding (Depth - 1, Name);
               if Kind /= Var and then Name in 1 .. T.Count and then Node_Is (Name, "let") then
                  Fail (Unexpected, D_First);   --  14.3.1: let is no lexical name
               end if;
               Look;
               if Is_P (Assign) then
                  Skip;
                  Assignment (Depth - 1, No_In, Init);
               elsif (Kind = Const or else (Name in 1 .. T.Count
                                           and then T.Nodes (Name).Kind /= Interpres.AST.Identifier))
                 and then not (No_In and then (Is_W ("in") or else Is_W ("of")))
               then
                  Fail (Unexpected, Tok.First);   --  const, and a pattern, need a value
               end if;
               Make (Declarator, D_First, D, A => Name, B => Init);
               Append (Head, Tail, D);
            end;
            Look;
            exit when not Is_P (Comma);
            Skip;
         end loop;
         Make (Var_Declaration, First, Id, A => Head, V => Kind);
      end Declarations;

      --  let starts a declaration when an identifier, [ or { follows it.
      procedure Starts_Let (Yes : out Boolean) is
         Mark : constant Saved := Save;
      begin
         Yes := False;
         if not Is_W ("let") then
            return;
         end if;
         Skip;
         Look;
         Yes := (Tok.Kind = Interpres.Lexer.Identifier and then not Reserved (Tok))
                or else Is_P (Left_Bracket) or else Is_P (Left_Brace) or else Is_W ("let");
         Restore (Mark);
      end Starts_Let;

      --  A statement, in a directive prologue while Prologue holds (11.2.1):
      --  string-literal statements at the start of a script or a function's
      --  body, of which 'use strict' makes the rest strict.
      procedure Directive_Statement (Depth : Natural; Prologue : in out Boolean; Id : out Node_Id) is
         Directive  : constant String (1 .. 10) := "use strict";
         Use_Strict : Boolean := False;
         Tk_First   : Positive := 1;
         Tk_Last    : Natural := 0;
      begin
         if Prologue then
            Look (Reg_Exp);
            if Tok.Kind = Interpres.Lexer.String_Literal then
               Tk_First := Tok.First;
               Tk_Last := Tok.Last;
               Use_Strict := Tok.Last - Tok.First = 11 and then Tok.Last <= S'Last
                 and then (for all K in 0 .. 9 => S (Tok.First + 1 + K)
                                                  = Character'Pos (Directive (K + 1)));
            else
               Prologue := False;
            end if;
         end if;
         Statement (Depth, Id);
         if Prologue then
            --  Only the string alone is a directive: 'use strict' + x is not.
            if Id in 1 .. T.Count and then T.Nodes (Id).Kind = Expression_Statement
              and then T.Nodes (Id).A in 1 .. T.Count
              and then T.Nodes (T.Nodes (Id).A).Kind = Interpres.AST.String_Literal
              and then T.Nodes (T.Nodes (Id).A).First = Tk_First
              and then T.Nodes (T.Nodes (Id).A).Last = Tk_Last
              and then not T.Nodes (T.Nodes (Id).A).Parens
            then
               if Use_Strict then
                  In_Strict := True;
               end if;
            else
               Prologue := False;
            end if;
         end if;
      end Directive_Statement;

      --  A loop's body: break and continue are allowed in it.
      procedure Loop_Statement (Depth : Natural; Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         Outer_Loops      : constant Natural := Loops;
         Outer_Breakables : constant Natural := Breakables;
      begin
         if Loops < Natural'Last then
            Loops := Loops + 1;
         end if;
         if Breakables < Natural'Last then
            Breakables := Breakables + 1;
         end if;
         Statement (Depth, Id);
         Loops := Outer_Loops;
         Breakables := Outer_Breakables;
      end Loop_Statement;

      --  async starts a function declaration when function follows it on the
      --  same line (15.8 AsyncFunctionDeclaration).
      procedure Starts_Async (Yes : out Boolean) is
         Mark : constant Saved := Save;
      begin
         Yes := False;
         if not Is_W ("async") then
            return;
         end if;
         Skip;
         Look;
         Yes := Is_W ("function") and then not Tok.Newline_Before;
         Restore (Mark);
      end Starts_Async;

      procedure Statement (Depth : Natural; Id : out Node_Id) is
         First   : Positive;
         Let_D   : Boolean;
         Async_D : Boolean;
      begin
         Id := 0;
         if Depth = 0 then
            Look;
            Fail (Too_Deep, Tok.First);
            return;
         end if;
         Look (Reg_Exp);
         First := Tok.First;
         if Failed then
            return;
         end if;
         Starts_Let (Let_D);
         Starts_Async (Async_D);
         if Is_P (Left_Brace) then
            Block_Body (Depth - 1, Id);
         elsif Is_P (Semicolon) then
            Skip;
            Make (Empty_Statement, First, Id);
         elsif Is_W ("var") or else Is_W ("const") or else Let_D then
            Declarations (Depth - 1, False, Id);
            Semicolon;
         elsif Is_W ("function") or else Async_D then
            declare
               Name  : Node_Id;
               Gen   : Boolean := False;
               Async : constant Boolean := Is_W ("async");
            begin
               if Async then
                  Skip;
                  Look;
               end if;
               Skip;   --  function
               Look;
               if Is_P (Star) then
                  Gen := True;
                  Skip;
                  Look;
               end if;
               Identifier_Node (Name);
               Function_Rest (Depth - 1, First, Function_Declaration, Name, Id, Async => Async, Gen => Gen);
            end;
         elsif Is_W ("class") then
            Class_Rest (Depth - 1, First, Class_Declaration, Id);
         elsif Is_W ("if") then
            Skip;
            declare
               Test, Yes, No : Node_Id := 0;
            begin
               Expect (Left_Paren);
               Expression (Depth - 1, False, Test);
               Expect (Right_Paren, Reg_Exp);
               Statement (Depth - 1, Yes);
               Look (Reg_Exp);
               if Is_W ("else") then
                  Skip;
                  Statement (Depth - 1, No);
               end if;
               Make (If_Statement, First, Id, A => Test, B => Yes, C => No);
            end;
         elsif Is_W ("while") then
            Skip;
            declare
               Test, Loop_Body : Node_Id;
            begin
               Expect (Left_Paren);
               Expression (Depth - 1, False, Test);
               Expect (Right_Paren, Reg_Exp);
               Loop_Statement (Depth - 1, Loop_Body);
               Make (While_Statement, First, Id, A => Test, D => Loop_Body);
            end;
         elsif Is_W ("do") then
            Skip;
            declare
               Test, Loop_Body : Node_Id;
            begin
               Loop_Statement (Depth - 1, Loop_Body);
               Look;
               if not Is_W ("while") then
                  Fail (Unexpected, Tok.First);
                  return;
               end if;
               Skip;
               Expect (Left_Paren);
               Expression (Depth - 1, False, Test);
               Expect (Right_Paren, Reg_Exp);
               Look (Reg_Exp);
               if Is_P (Semicolon) then
                  Skip;   --  13.7.2: after do-while, a semicolon is optional
               end if;
               Make (Do_While_Statement, First, Id, A => Test, D => Loop_Body);
            end;
         elsif Is_W ("for") then
            Skip;
            declare
               Init, Test, Update, Loop_Body : Node_Id := 0;
               Kind : Node_Kind := For_Statement;
               Let_F : Boolean;
               Await_F : Boolean := False;   --  for await ( ... of ... ), in async code
            begin
               Look;
               if In_Async and then Is_W ("await") then
                  Skip;
                  Await_F := True;
               end if;
               Expect (Left_Paren, Reg_Exp);
               Look (Reg_Exp);
               Starts_Let (Let_F);
               if not Await_F and then Is_W ("async") and then not Tok.Escaped then
                  --  14.7.5: for ( async of is refused, for a reader's sake.
                  declare
                     Mark : constant Saved := Save;
                  begin
                     Skip;
                     Look;
                     if Is_W ("of") then
                        Skip;
                        Look;
                        if not Is_P (Arrow) then
                           Fail (Unexpected, Tok.First);
                        end if;
                     end if;
                     Restore (Mark);
                  end;
               end if;
               if Is_P (Semicolon) then
                  null;
               elsif Is_W ("var") or else Is_W ("const") or else Let_F then
                  Declarations (Depth - 1, True, Init);
               else
                  Expression (Depth - 1, True, Init);
               end if;
               Look;
               if Is_W ("in") or else Is_W ("of") then
                  Kind := (if Is_W ("in") then For_In_Statement else For_Of_Statement);
                  if Init in 1 .. T.Count and then T.Nodes (Init).Kind /= Var_Declaration then
                     if T.Nodes (Init).Kind in Array_Expression | Object_Expression then
                        To_Pattern (Init, False, Max_Depth);
                     elsif not Is_Target (Init) then
                        Fail (Bad_Target, Tok.First);
                     end if;
                  elsif Init in 1 .. T.Count and then T.Nodes (Init).A in 1 .. T.Count
                    and then T.Nodes (T.Nodes (Init).A).Next /= 0
                  then
                     Fail (Unexpected, Tok.First);   --  one declarator only
                  end if;
                  Skip;
                  if Kind = For_Of_Statement then
                     Assignment (Depth - 1, False, Test);
                  else
                     Expression (Depth - 1, False, Test);
                  end if;
               else
                  Expect (Semicolon, Reg_Exp);
                  Look (Reg_Exp);
                  if not Is_P (Semicolon) then
                     Expression (Depth - 1, False, Test);
                  end if;
                  Expect (Semicolon, Reg_Exp);
                  Look (Reg_Exp);
                  if not Is_P (Right_Paren) then
                     Expression (Depth - 1, False, Update);
                  end if;
               end if;
               if Await_F and then Kind /= For_Of_Statement then
                  Look;
                  Fail (Unexpected, Tok.First);
               end if;
               Expect (Right_Paren, Reg_Exp);
               Loop_Statement (Depth - 1, Loop_Body);
               if Kind = For_Statement then
                  Make (For_Statement, First, Id, A => Init, B => Test, C => Update, D => Loop_Body);
               else
                  Make (Kind, First, Id, A => Init, B => Test, D => Loop_Body, Async => Await_F);
               end if;
            end;
         elsif Is_W ("return") or else Is_W ("throw") then
            declare
               Is_Throw : constant Boolean := Is_W ("throw");
               E        : Node_Id := 0;
            begin
               if not Is_Throw and then not In_Function then
                  Fail (Unexpected, First);   --  return outside a function
               end if;
               Skip;
               Look (Reg_Exp);
               --  12.10: return and throw take nothing past a line break.
               if not (Is_P (Semicolon) or else Is_P (Right_Brace) or else Tok.Kind = End_Of_Input
                       or else Tok.Newline_Before)
               then
                  Expression (Depth - 1, False, E);
               elsif Is_Throw then
                  Fail (Unexpected, Tok.First);   --  throw needs its expression on its line
               end if;
               Semicolon;
               Make ((if Is_Throw then Throw_Statement else Return_Statement), First, Id, A => E);
            end;
         elsif Is_W ("break") or else Is_W ("continue") then
            declare
               Is_Break : constant Boolean := Is_W ("break");
               Label    : Node_Id := 0;
            begin
               Skip;
               Look;
               if Tok.Kind = Interpres.Lexer.Identifier and then not Tok.Newline_Before and then not Reserved (Tok) then
                  Identifier_Node (Label);
                  declare
                     Found : Boolean := False;
                  begin
                     if Label in 1 .. T.Count then
                        for L in Label_Base + 1 .. Label_Count loop
                           if Same_Name (Labels (L).First, Labels (L).Last, T.Nodes (Label).First, T.Nodes (Label).Last)
                             and then (Is_Break or else Labels (L).Iteration)
                           then
                              Found := True;
                           end if;
                        end loop;
                     end if;
                     if not Found then
                        Fail (Unexpected, First);   --  no such label around (14.8.1, 14.9.1)
                     end if;
                  end;
               elsif (if Is_Break then Breakables = 0 else Loops = 0) then
                  Fail (Unexpected, First);   --  break outside a loop or switch, continue a loop
               end if;
               Semicolon;
               Make ((if Is_Break then Break_Statement else Continue_Statement), First, Id, A => Label);
            end;
         elsif Is_W ("try") then
            Skip;
            declare
               Blk, Param, Handler, Final : Node_Id := 0;
            begin
               Block_Body (Depth - 1, Blk);
               Look;
               if Is_W ("catch") then
                  Skip;
                  Look;
                  if Is_P (Left_Paren) then
                     Skip;
                     Binding (Depth - 1, Param);
                     Expect (Right_Paren);
                  end if;
                  Block_Body (Depth - 1, Handler);
               end if;
               Look;
               if Is_W ("finally") then
                  Skip;
                  Block_Body (Depth - 1, Final);
               end if;
               if Handler = 0 and then Final = 0 and then not Failed then
                  Fail (Unexpected, Tok.First);
               end if;
               Make (Try_Statement, First, Id, A => Blk, B => Param, C => Handler, D => Final);
            end;
         elsif Is_W ("switch") then
            Skip;
            declare
               Disc        : Node_Id;
               Head, Tail  : Node_Id := 0;
               Had_Default : Boolean := False;
               Outer_Breakables : constant Natural := Breakables;
            begin
               Expect (Left_Paren);
               Expression (Depth - 1, False, Disc);
               Expect (Right_Paren);
               Expect (Left_Brace, Reg_Exp);
               if Breakables < Natural'Last then
                  Breakables := Breakables + 1;
               end if;
               loop
                  exit when Failed;
                  Look (Reg_Exp);
                  exit when Is_P (Right_Brace);
                  declare
                     C_First   : constant Positive := Tok.First;
                     Test, C   : Node_Id := 0;
                     SH, ST, N : Node_Id := 0;
                     Default   : Boolean := False;
                  begin
                     if Is_W ("case") then
                        Skip;
                        Expression (Depth - 1, False, Test);
                     elsif Is_W ("default") then
                        if Had_Default then
                           Fail (Unexpected, Tok.First);   --  14.12.1: one default
                        end if;
                        Had_Default := True;
                        Skip;
                        Default := True;
                     else
                        Fail (Unexpected, Tok.First);
                        return;
                     end if;
                     Expect (Colon, Reg_Exp);
                     loop
                        exit when Failed;
                        Look (Reg_Exp);
                        exit when Is_P (Right_Brace) or else Is_W ("case") or else Is_W ("default")
                          or else Tok.Kind = End_Of_Input;
                        Statement (Depth - 1, N);
                        Append (SH, ST, N);
                     end loop;
                     Make (Switch_Case, C_First, C, A => Test, B => SH, V => (if Default then Default_Case else None));
                     Append (Head, Tail, C);
                  end;
               end loop;
               Breakables := Outer_Breakables;
               Expect (Right_Brace, Reg_Exp);
               Make (Switch_Statement, First, Id, A => Disc, B => Head);
            end;
         elsif Is_W ("with") then
            --  14.11: sloppy code only.
            if In_Strict then
               Fail (Unexpected, First);
            end if;
            Skip;
            declare
               Obj, Body_Node : Node_Id;
            begin
               Expect (Left_Paren);
               Expression (Depth - 1, False, Obj);
               Expect (Right_Paren, Reg_Exp);
               Statement (Depth - 1, Body_Node);
               Make (With_Statement, First, Id, A => Obj, D => Body_Node);
            end;
         elsif Is_W ("debugger") then
            Skip;
            Semicolon;
            Make (Debugger_Statement, First, Id);
         else
            --  A label, or an expression statement.
            if Tok.Kind = Interpres.Lexer.Identifier and then not Reserved (Tok) then
               declare
                  Mark : constant Saved := Save;
                  Label : Node_Id;
               begin
                  Skip;
                  Look;
                  if Is_P (Colon) then
                     Restore (Mark);
                     Look;
                     Identifier_Node (Label);
                     Look;
                     Skip;   --  the colon
                     Look (Reg_Exp);
                     if Label not in 1 .. T.Count then
                        return;
                     end if;
                     for L in Label_Base + 1 .. Label_Count loop
                        if Same_Name (Labels (L).First, Labels (L).Last, T.Nodes (Label).First, T.Nodes (Label).Last)
                        then
                           Fail (Unexpected, First);   --  14.13.1: a label inside itself
                        end if;
                     end loop;
                     if Label_Count = Max_Labels then
                        Fail (Too_Deep, First);
                        return;
                     end if;
                     declare
                        Labelled : Node_Id;
                        Iter     : constant Boolean := Is_W ("for") or else Is_W ("while") or else Is_W ("do");
                     begin
                        Label_Count := Label_Count + 1;
                        Labels (Label_Count) :=
                          (First => T.Nodes (Label).First, Last => Natural'Max (T.Nodes (Label).Last, 1),
                           Body_First => Tok.First, Iteration => Iter);
                        --  a: b: for ...: the labels before name the loop too.
                        declare
                           L : Natural := Label_Count;
                        begin
                           while L > Label_Base + 1 and then Labels (L - 1).Body_First = Labels (L).First loop
                              Labels (L - 1).Iteration := Iter;
                              L := L - 1;
                           end loop;
                        end;
                        Statement (Depth - 1, Labelled);
                        if Label_Count > Label_Base then
                           Label_Count := Label_Count - 1;
                        end if;
                        Make (Labeled_Statement, First, Id, A => Label, B => Labelled);
                     end;
                     return;
                  end if;
                  Restore (Mark);
               end;
            end if;
            declare
               E : Node_Id;
            begin
               Expression (Depth - 1, False, E);
               Semicolon;
               Make (Expression_Statement, First, Id, A => E);
            end;
         end if;
      end Statement;

      --  import ( or import . : an expression statement, not a declaration.
      procedure Import_Expression_Next (Yes : out Boolean) is
         Mark : constant Saved := Save;
      begin
         Skip;
         Look;
         Yes := Is_P (Left_Paren) or else Is_P (Dot);
         Restore (Mark);
      end Import_Expression_Next;

      --  16.2.2 ModuleExportName: an identifier name or a string.
      procedure Export_Name (Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
      begin
         Id := 0;
         Look;
         if Tok.Kind = Interpres.Lexer.String_Literal then
            declare
               N_First : constant Positive := Tok.First;
            begin
               Skip;
               Make (Interpres.AST.String_Literal, N_First, Id);
            end;
         else
            Identifier_Node (Id, Any_Word => True);
         end if;
      end Export_Name;

      --  from 'specifier' [with { attributes }]
      procedure From_Clause (Source, Attributes : out Node_Id; Need_From : Boolean := True)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
      begin
         Source := 0;
         Attributes := 0;
         Look;
         if Need_From then
            if not Is_W ("from") then
               Fail (Unexpected, Tok.First);
               return;
            end if;
            Skip;
            Look;
         end if;
         if Tok.Kind /= Interpres.Lexer.String_Literal then
            Fail (Unexpected, Tok.First);
            return;
         end if;
         declare
            N_First : constant Positive := Tok.First;
         begin
            Skip;
            Make (Interpres.AST.String_Literal, N_First, Source);
         end;
         Look;
         if Is_W ("with") and then not Tok.Newline_Before then
            Skip;
            Look;
            if not Is_P (Left_Brace) then
               Fail (Unexpected, Tok.First);
               return;
            end if;
            Object_Literal (Max_Depth, Attributes);
         end if;
      end From_Clause;

      --  { a, b as c, 'd' as e }, for import (Exporting False) or export.
      procedure Specifiers (Exporting : Boolean; Head : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         Tail : Node_Id := 0;
      begin
         Head := 0;
         Expect (Left_Brace);
         loop
            exit when Failed;
            Look;
            exit when Is_P (Right_Brace);
            declare
               S_First        : constant Positive := Tok.First;
               Name, Local, N : Node_Id := 0;
            begin
               Export_Name (Name);
               Look;
               if Is_W ("as") then
                  Skip;
                  if Exporting then
                     Export_Name (Local);
                  else
                     Look;
                     Identifier_Node (Local);
                  end if;
               else
                  Local := Name;
               end if;
               if Exporting then
                  Make (Export_Specifier, S_First, N, A => Name, B => Local);
               else
                  Make (Import_Specifier, S_First, N, A => Name, B => Local);
               end if;
               Append (Head, Tail, N);
            end;
            Look;
            exit when not Is_P (Comma);
            Skip;
         end loop;
         Expect (Right_Brace);
      end Specifiers;

      --  An import's specifiers: [default] [, * as ns | , { ... }].
      procedure Import_Clause (Head : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         Tail, N : Node_Id := 0;
      begin
         Head := 0;
         Look;
         if Tok.Kind = Interpres.Lexer.Identifier then
            declare
               D_First : constant Positive := Tok.First;
               Local   : Node_Id;
            begin
               Identifier_Node (Local);
               Make (Import_Specifier, D_First, N, B => Local, V => Default_Case);
               Append (Head, Tail, N);
            end;
            Look;
            if not Is_P (Comma) then
               return;
            end if;
            Skip;
            Look;
         end if;
         if Is_P (Star) then
            declare
               D_First : constant Positive := Tok.First;
               Local   : Node_Id;
            begin
               Skip;
               Look;
               if not Is_W ("as") then
                  Fail (Unexpected, Tok.First);
                  return;
               end if;
               Skip;
               Look;
               Identifier_Node (Local);
               Make (Import_Specifier, D_First, N, B => Local, V => Namespace);
               Append (Head, Tail, N);
            end;
         elsif Is_P (Left_Brace) then
            --  The braces' specifiers, one by one onto the list.
            Expect (Left_Brace);
            loop
               exit when Failed;
               Look;
               exit when Is_P (Right_Brace);
               declare
                  S_First     : constant Positive := Tok.First;
                  Name, Local : Node_Id := 0;
               begin
                  Export_Name (Name);
                  Look;
                  if Is_W ("as") then
                     Skip;
                     Look;
                     Identifier_Node (Local);
                  else
                     Local := Name;
                  end if;
                  Make (Import_Specifier, S_First, N, A => Name, B => Local);
                  Append (Head, Tail, N);
               end;
               Look;
               exit when not Is_P (Comma);
               Skip;
            end loop;
            Expect (Right_Brace);
         else
            Fail (Unexpected, Tok.First);
         end if;
      end Import_Clause;

      --  16.2.2 ImportDeclaration, 16.2.3 ExportDeclaration.
      procedure Module_Item (Id : out Node_Id)
      with Pre => Well_Formed (T), Post => Well_Formed (T)
      is
         First : constant Positive := Tok.First;
         Source, Attributes : Node_Id := 0;
      begin
         Id := 0;
         if Is_W ("import") then
            Skip;
            Look;
            if Tok.Kind = Interpres.Lexer.String_Literal then
               From_Clause (Source, Attributes, Need_From => False);   --  import 'm';
               Semicolon;
               Make (Import_Declaration, First, Id, B => Attributes, C => Source);
               return;
            end if;
            declare
               Head : Node_Id;
            begin
               Import_Clause (Head);
               From_Clause (Source, Attributes);
               Semicolon;
               Make (Import_Declaration, First, Id, A => Head, B => Attributes, C => Source);
            end;
            return;
         end if;
         --  export
         Skip;
         Look (Reg_Exp);
         if Is_P (Star) then
            declare
               Exported : Node_Id := 0;
            begin
               Skip;
               Look;
               if Is_W ("as") then
                  Skip;
                  Export_Name (Exported);
               end if;
               From_Clause (Source, Attributes);
               Semicolon;
               Make (Export_All, First, Id, A => Exported, B => Attributes, C => Source);
            end;
         elsif Is_P (Left_Brace) then
            declare
               Specs : Node_Id;
            begin
               Specifiers (True, Specs);
               Look;
               if Is_W ("from") then
                  From_Clause (Source, Attributes);
               end if;
               Semicolon;
               Make (Export_Named, First, Id, B => Specs, C => Source, D => Attributes);
            end;
         elsif Is_W ("default") then
            Skip;
            Look (Reg_Exp);
            declare
               D       : Node_Id;
               Async_D : Boolean;
            begin
               Starts_Async (Async_D);
               if Is_W ("function") or else Is_W ("class") or else Async_D then
                  --  A declaration whose name may be left out.
                  declare
                     D_First : constant Positive := Tok.First;
                     Name    : Node_Id := 0;
                     Gen     : Boolean := False;
                  begin
                     if Is_W ("class") then
                        Class_Rest (Max_Depth, D_First, Class_Declaration, D, Anonymous => True);
                     else
                        if Async_D then
                           Skip;
                           Look;
                        end if;
                        Skip;   --  function
                        Look;
                        if Is_P (Star) then
                           Gen := True;
                           Skip;
                           Look;
                        end if;
                        if not Is_P (Left_Paren) then
                           Identifier_Node (Name);
                        end if;
                        Function_Rest (Max_Depth, D_First, Function_Declaration, Name, D,
                                       Async => Async_D, Gen => Gen);
                     end if;
                  end;
               else
                  Assignment (Max_Depth, False, D);
                  Semicolon;
               end if;
               Make (Export_Default, First, Id, A => D);
            end;
         else
            declare
               D : Node_Id;
            begin
               Statement (Max_Depth, D);
               if not Failed and then D in 1 .. T.Count
                 and then T.Nodes (D).Kind not in Var_Declaration | Function_Declaration | Class_Declaration
               then
                  Fail (Unexpected, First);
               end if;
               Make (Export_Named, First, Id, A => D);
            end;
         end if;
      end Module_Item;

      Head, Tail : Node_Id := 0;
      N          : Node_Id;
      Prologue   : Boolean := not Is_Module;
      Import_Call : Boolean;
   begin
      Root := 0;
      R := (Ok, 1);
      In_Async := Is_Module;   --  a module's top level may await (16.2.1)
      In_Strict := Is_Module;  --  and is strict (11.2.2)
      In_Function := Kind = Function_Body;
      In_Target := Kind = Function_Body;
      loop
         exit when Failed;
         Look (Reg_Exp);
         exit when Tok.Kind = End_Of_Input;
         Import_Call := False;
         if Is_Module and then Is_W ("import") then
            Import_Expression_Next (Import_Call);
         end if;
         if Is_Module and then (Is_W ("export") or else (Is_W ("import") and then not Import_Call)) then
            Module_Item (N);
         else
            Directive_Statement (Max_Depth, Prologue, N);
         end if;
         Append (Head, Tail, N);
      end loop;
      --  13.2.5.1: { a = 1 } that no pattern took.
      --  And 15.7.1: a private name no enclosing class declares.
      for K in 1 .. T.Count loop
         if T.Nodes (K).Cover
           or else (T.Nodes (K).Kind in Interpres.AST.Identifier | Private_Identifier
                    and then (T.Nodes (K).Flag or else T.Nodes (K).Kind = Private_Identifier)
                    and then not T.Nodes (K).Static)
         then
            Fail (Unexpected, T.Nodes (K).First);
         end if;
      end loop;
      Prev_Last := S'Last;
      Make (Program, 1, Root, A => Head);
      if Failed then
         Root := 0;
      end if;
   end Parse;

end Interpres.Parser;
