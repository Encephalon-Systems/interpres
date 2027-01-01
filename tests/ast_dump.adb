--  ast_dump <source>: the script's tree as one S-expression, in the form
--  tests/estree_dump.js prints acorn's ESTree, so that the two compare
--  line for line; or the parse error.
with Ada.Text_IO;            use Ada.Text_IO;
with Ada.Command_Line;       use Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Interpres;              use Interpres;
with Interpres.AST;          use Interpres.AST;
with Interpres.Lexer;        use Interpres.Lexer;
with Interpres.Parser;       use Interpres.Parser;

procedure AST_Dump is
   Name   : constant String := Argument (1);
   Kind   : constant Source_Kind :=
     (if Argument_Count < 2 then Script elsif Argument (2) = "module" then Module
      elsif Argument (2) = "body" then Function_Body else Script);
   Size : constant Natural := Natural (Ada.Directories.Size (Name));
   type Text_Access is access Text;
   Src  : constant Text_Access := new Text'[1 .. Size => 0];
   F    : Ada.Streams.Stream_IO.File_Type;
   type Tree_Access is access Tree;
   T    : constant Tree_Access := new Tree (Capacity => 400_000);
   Root : Node_Id;
   R    : Interpres.Parser.Result;

   function Raw (N : Real_Node) return String is
      First : constant Positive := T.Nodes (N).First;
      Last  : constant Natural := T.Nodes (N).Last;
      Out_S : String (1 .. Natural'Max (0, Last - First + 1));
   begin
      for K in Out_S'Range loop
         Out_S (K) := Character'Val (Src (First + K - 1));
      end loop;
      return Out_S;
   end Raw;

   procedure Show (N : Node_Id);

   procedure Show_List (N : Node_Id) is
      K : Node_Id := N;
   begin
      while K /= 0 loop
         Put (" ");
         Show (K);
         K := T.Nodes (K).Next;
      end loop;
   end Show_List;

   procedure Opt (N : Node_Id) is
   begin
      Put (" ");
      if N = 0 then
         Put ("-");
      else
         Show (N);
      end if;
   end Opt;

   function Op_Of (X : Node) return String is
     (if X.Op in Real_Punctuator then Spelling (X.Op)
      else (case X.Var is when Get => (if X.Kind = Unary_Expression then "typeof" else "instanceof"),
                          when Set => (if X.Kind = Unary_Expression then "void" else "in"),
                          when Init => "delete", when others => "?"));

   procedure Params (N : Node_Id) is
      K : Node_Id := (if N = 0 then 0 else T.Nodes (N).A);
   begin
      Put (" (Params");
      while K /= 0 loop
         Put (" ");
         declare
            X : constant Node := T.Nodes (K);
         begin
            if X.Kind = Assignment_Expression then
               Put ("(Default ");
               Show (X.A);
               Put (" ");
               Show (X.B);
               Put (")");
            elsif X.Kind = Spread_Element then
               Put ("(Rest ");
               Show (X.A);
               Put (")");
            else
               Show (K);
            end if;
         end;
         K := T.Nodes (K).Next;
      end loop;
      Put (")");
   end Params;

   procedure Show (N : Node_Id) is
      X : constant Node := T.Nodes (N);
   begin
      case X.Kind is
         when Identifier | Number_Literal | String_Literal | Regexp_Literal | Private_Identifier =>
            Put (Raw (N));
         when Boolean_Literal | Null_Literal =>
            Put (Raw (N));
         when This_Expression =>
            Put ("this");
         when Hole =>
            Put ("hole");
         when Program | Block =>
            Put ("(" & (if X.Kind = Program then "Program" else "Block"));
            Show_List (X.A);
            Put (")");
         when Var_Declaration =>
            Put ("(VarDecl " & (case X.Var is when Let => "let", when Const => "const", when others => "var"));
            Show_List (X.A);
            Put (")");
         when Declarator =>
            Put ("(Declarator");
            Opt (X.A);
            Opt (X.B);
            Put (")");
         when Function_Declaration | Function_Expression | Arrow_Function =>
            Put ("(" & (if X.Kind = Arrow_Function then "Arrow" else "Function")
                 & (if X.Async then " async" else "") & (if X.Flag then " gen" else ""));
            if X.Kind /= Arrow_Function then
               Opt (X.A);
            end if;
            Params (X.B);
            Opt (X.C);
            Put (")");
         when Return_Statement | Throw_Statement | Expression_Statement =>
            Put ("(" & (case X.Kind is when Return_Statement => "Return", when Throw_Statement => "Throw",
                                       when others => "Expr"));
            Opt (X.A);
            Put (")");
         when If_Statement =>
            Put ("(If");
            Opt (X.A);
            Opt (X.B);
            Opt (X.C);
            Put (")");
         when For_Statement =>
            Put ("(For");
            Opt (X.A);
            Opt (X.B);
            Opt (X.C);
            Opt (X.D);
            Put (")");
         when For_In_Statement | For_Of_Statement =>
            Put ("(" & (if X.Kind = For_In_Statement then "ForIn" else "ForOf") & (if X.Async then " await" else ""));
            Opt (X.A);
            Opt (X.B);
            Opt (X.D);
            Put (")");
         when While_Statement | Do_While_Statement =>
            Put ("(" & (if X.Kind = While_Statement then "While" else "DoWhile"));
            Opt (X.A);
            Opt (X.D);
            Put (")");
         when Break_Statement | Continue_Statement =>
            Put ("(" & (if X.Kind = Break_Statement then "Break" else "Continue"));
            Opt (X.A);
            Put (")");
         when Try_Statement =>
            Put ("(Try");
            Opt (X.A);
            Opt (X.B);
            Opt (X.C);
            Opt (X.D);
            Put (")");
         when With_Statement =>
            Put ("(With");
            Opt (X.A);
            Opt (X.D);
            Put (")");
         when Empty_Statement =>
            Put ("(Empty)");
         when Debugger_Statement =>
            Put ("(Debugger)");
         when Switch_Statement =>
            Put ("(Switch");
            Opt (X.A);
            Show_List (X.B);
            Put (")");
         when Switch_Case =>
            Put ("(Case");
            Opt (X.A);
            Show_List (X.B);
            Put (")");
         when Labeled_Statement =>
            Put ("(Label");
            Opt (X.A);
            Opt (X.B);
            Put (")");
         when Template_Literal =>
            Put ("(Template");
            declare
               K : Node_Id := X.A;
            begin
               while K /= 0 loop
                  if T.Nodes (K).A /= 0 then
                     Put (" ");
                     Show (T.Nodes (K).A);
                  end if;
                  K := T.Nodes (K).Next;
               end loop;
            end;
            Put (")");
         when Await_Expression =>
            Put ("(Await");
            Opt (X.A);
            Put (")");
         when Yield_Expression =>
            Put ("(Yield" & (if X.Flag then " delegate" else ""));
            Opt (X.A);
            Put (")");
         when Super_Expression =>
            Put ("super");
         when Class_Declaration | Class_Expression =>
            Put ("(Class");
            Opt (X.A);
            Opt (X.B);
            Show_List (X.C);
            Put (")");
         when Method_Definition =>
            Put ("(Method " & (case X.Var is when Get => "get", when Set => "set", when Init => "constructor",
                               when others => "method")
                 & (if X.Static then " static" else "") & (if X.Flag then " computed" else ""));
            Opt (X.A);
            Opt (X.B);
            Put (")");
         when Field_Definition =>
            Put ("(Field" & (if X.Static then " static" else "") & (if X.Flag then " computed" else ""));
            Opt (X.A);
            Opt (X.B);
            Put (")");
         when Static_Block =>
            Put ("(StaticBlock");
            Show_List (X.A);
            Put (")");
         when Import_Call =>
            Put ("(ImportCall");
            Opt (X.A);
            Opt (X.B);
            Put (")");
         when Import_Declaration =>
            Put ("(Import");
            Show_List (X.A);
            Opt (X.C);
            Put (")");
         when Import_Specifier =>
            case X.Var is
               when Default_Case =>
                  Put ("(Default");
               when Namespace =>
                  Put ("(Namespace");
               when others =>
                  Put ("(Spec");
                  Opt (X.A);
            end case;
            Opt (X.B);
            Put (")");
         when Export_Specifier =>
            Put ("(Spec");
            Opt (X.A);
            Opt (X.B);
            Put (")");
         when Export_Named =>
            Put ("(ExportNamed");
            Opt (X.A);
            Show_List (X.B);
            Opt (X.C);
            Put (")");
         when Export_Default =>
            Put ("(ExportDefault");
            Opt (X.A);
            Put (")");
         when Export_All =>
            Put ("(ExportAll");
            Opt (X.A);
            Opt (X.C);
            Put (")");
         when Template_Part | Parameter_List =>
            Put ("?");
         when Array_Expression =>
            Put ("(Array");
            Show_List (X.A);
            Put (")");
         when Object_Expression =>
            Put ("(Object");
            Show_List (X.A);
            Put (")");
         when Property =>
            Put ("(Prop " & (case X.Var is when Get => "get", when Set => "set", when others => "init")
                 & (if X.Var = Method then " method" elsif X.Var = Shorthand then " short" else "")
                 & (if X.Flag then " computed" else ""));
            Opt (X.A);
            if X.Var /= Shorthand or else X.B /= 0 then
               Opt (X.B);
            end if;
            Put (")");
         when Spread_Element =>
            Put ("(Spread");
            Opt (X.A);
            Put (")");
         when Unary_Expression =>
            Put ("(Unary " & Op_Of (X));
            Opt (X.A);
            Put (")");
         when Update_Expression =>
            Put ("(Update " & Op_Of (X) & (if X.Var = Prefix then " prefix" else " postfix"));
            Opt (X.A);
            Put (")");
         when Binary_Expression | Logical_Expression | Assignment_Expression =>
            Put ("(" & (case X.Kind is when Binary_Expression => "Binary", when Logical_Expression => "Logical",
                                       when others => "Assign") & " " & Op_Of (X));
            Opt (X.A);
            Opt (X.B);
            Put (")");
         when Conditional_Expression =>
            Put ("(Cond");
            Opt (X.A);
            Opt (X.B);
            Opt (X.C);
            Put (")");
         when Call_Expression | New_Expression =>
            Put ("(" & (if X.Kind = Call_Expression then "Call" else "New")
                 & (if X.Var = Optional then " optional" else ""));
            Opt (X.A);
            Show_List (X.B);
            Put (")");
         when Member_Expression =>
            if X.A = 0 then
               Put ("(MetaProperty " & (if X.Flag then "import " else "new ") & Raw (X.B) & ")");
            else
               Put ("(Member " & (if X.Var = Computed then "computed" else "dot")
                    & (if X.Flag then " optional" else ""));
               Opt (X.A);
               Opt (X.B);
               Put (")");
            end if;
         when Sequence_Expression =>
            Put ("(Seq");
            Show_List (X.A);
            Put (")");
         when Tagged_Template =>
            Put ("(Tagged");
            Opt (X.A);
            Opt (X.B);
            Put (")");
      end case;
   end Show;
begin
   Ada.Streams.Stream_IO.Open (F, Ada.Streams.Stream_IO.In_File, Name);
   Byte_Array'Read (Ada.Streams.Stream_IO.Stream (F), Src.all);
   Ada.Streams.Stream_IO.Close (F);
   Parse (Src.all, T.all, Root, R, Kind);
   if R.Status /= Ok then
      Put_Line ("ERROR " & Parse_Status'Image (R.Status) & R.At_Pos'Image);
      Set_Exit_Status (1);
   else
      --  One statement a line, so that a difference is easy to find.
      declare
         K : Node_Id := T.Nodes (Root).A;
      begin
         Put_Line ("(Program");
         while K /= 0 loop
            Show (K);
            New_Line;
            K := T.Nodes (K).Next;
         end loop;
         Put_Line (")");
      end;
   end if;
end AST_Dump;
