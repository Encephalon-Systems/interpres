--  The abstract syntax tree, in an arena: nodes are numbered from 1 in
--  the order they are made, and every node's children were made before
--  it (a child's number is below its parent's), so a tree is acyclic by
--  construction, and Well_Formed says so of the whole arena.
--
--  Lists (statements, arguments, elements, properties) are chains through
--  Next, each link to a later node of the same list; the list's head is
--  a child of the node that holds the list.
with Interpres.Lexer; use Interpres.Lexer;

package Interpres.AST with SPARK_Mode is

   Max_Nodes : constant := 2**22;
   subtype Node_Id is Natural range 0 .. Max_Nodes;   --  0: none
   subtype Real_Node is Node_Id range 1 .. Max_Nodes;

   --  Statements, then expressions (from Identifier).
   type Node_Kind is
     (Program, Var_Declaration, Declarator, Function_Declaration, Return_Statement, If_Statement,
      For_Statement, For_In_Statement, For_Of_Statement, While_Statement, Do_While_Statement,
      Break_Statement, Continue_Statement, Throw_Statement, Try_Statement, Block, Expression_Statement,
      Empty_Statement, Switch_Statement, Switch_Case, Labeled_Statement, Debugger_Statement,
      Identifier, Number_Literal, String_Literal, Template_Literal, Template_Part, Regexp_Literal,
      Boolean_Literal, Null_Literal, This_Expression, Array_Expression, Hole, Object_Expression, Property,
      Function_Expression, Arrow_Function, Unary_Expression, Update_Expression, Binary_Expression,
      Logical_Expression, Assignment_Expression, Conditional_Expression, Call_Expression, New_Expression,
      Member_Expression, Sequence_Expression, Spread_Element, Tagged_Template, Parameter_List,
      Await_Expression, Yield_Expression, Super_Expression, Class_Declaration, Class_Expression,
      Method_Definition, Field_Definition, Static_Block,
      Import_Call, Import_Declaration, Import_Specifier, Export_Named, Export_Default, Export_All,
      Export_Specifier, Private_Identifier, With_Statement);

   --  The kind of a declaration (var, let, const), of a property (init,
   --  get, set), of a member (dot, computed), of a literal (true, false).
   type Variant is (None, Var, Let, Const, Init, Get, Set, Shorthand, Method, Dot, Computed, Is_True, Is_False,
                    Prefix, Postfix, Optional, Default_Case, Namespace);

   type Node is record
      Kind     : Node_Kind := Program;
      First    : Positive := 1;            --  its source bytes
      Last     : Natural := 0;
      A, B, C, D : Node_Id := 0;           --  children, by kind (below)
      Next     : Node_Id := 0;             --  the next in its list
      Op       : Punctuator_Kind := None;  --  an operator
      Var      : Variant := None;
      Flag     : Boolean := False;         --  a computed key; a generator; yield*
      Async    : Boolean := False;         --  an async function, arrow or method
      Static   : Boolean := False;         --  a static class member
      Parens   : Boolean := False;         --  written in parentheses
      Cover    : Boolean := False;         --  { a = 1 }, not yet taken as a pattern
   end record;
   --  Children, by kind:
   --    Program, Block:              A = first statement
   --    Var_Declaration:             A = first Declarator (Var says which)
   --    Declarator:                  A = name (Identifier), B = initialiser
   --    Function_*, Arrow_Function:  A = name, B = Parameter_List, C = body (Block, or an
   --                                 expression for an arrow whose body is one)
   --    Parameter_List:              A = first parameter (Identifier, or an Assignment
   --                                 for a default, or a Spread_Element for a rest)
   --    Return, Throw, Expression_Statement: A = expression
   --    If:                          A = test, B = then, C = else
   --    For:                         A = init, B = test, C = update, D = body
   --    For_In, For_Of:              A = left, B = right, D = body
   --    While, Do_While:             A = test, D = body
   --    Break, Continue:             A = label
   --    Try:                         A = block, B = catch parameter, C = catch block, D = finally
   --    Switch:                      A = discriminant, B = first Switch_Case
   --    Switch_Case:                 A = test (none for default), B = first statement
   --    Labeled:                     A = label, B = body
   --    Template_Literal:            A = first Template_Part; each part's A is the expression after it
   --    Array_Expression:            A = first element (Hole for an elision)
   --    Object_Expression:           A = first Property: A = key, B = value
   --    Unary, Update, Spread:       A = operand
   --    Binary, Logical, Assignment: A = left, B = right
   --    Conditional:                 A = test, B = consequent, C = alternate
   --    Call, New:                   A = callee, B = first argument
   --    Member:                      A = object, B = property
   --    Sequence:                    A = first expression
   --    Tagged_Template:             A = tag, B = the Template_Literal
   --    Await, Yield:                A = argument (Yield's Flag: yield*)
   --    Class_*:                     A = name, B = superclass, C = first member
   --    Method_Definition:           A = key, B = the Function_Expression (Var: Method, Get, Set,
   --                                 or Init for the constructor; Flag: computed key)
   --    Field_Definition:            A = key, B = initialiser (Flag: computed key)
   --    Static_Block:                A = first statement
   --    Import_Call:                 A = specifier, B = options
   --    Import_Declaration:          A = first Import_Specifier, B = attributes, C = source
   --    Import_Specifier:            A = imported name, B = local (Var: Default_Case for
   --                                 a default import, Namespace for * as)
   --    Export_Named:                A = declaration, B = first Export_Specifier, C = source,
   --                                 D = attributes
   --    Export_Default:              A = declaration or expression
   --    Export_All:                  A = exported name, B = attributes, C = source
   --    Export_Specifier:            A = local, B = exported
   --    With_Statement:              A = object, D = body (sloppy code only)
   --    Member_Expression with A = 0 is a meta property: new.target, or
   --    import.meta (Flag)

   type Node_Array is array (Real_Node range <>) of Node;

   type Tree (Capacity : Real_Node) is record
      Nodes : Node_Array (1 .. Capacity);
      Count : Node_Id := 0;
   end record;

   function Below (N : Node_Id; Limit : Node_Id) return Boolean is (N < Limit);

   --  Every node's children and next link are nodes already in the
   --  arena: children before it, the next link after it.
   function Well_Formed (T : Tree) return Boolean is
     (T.Count <= T.Capacity
      and then (for all N in 1 .. T.Count =>
                  Below (T.Nodes (N).A, N) and then Below (T.Nodes (N).B, N)
                  and then Below (T.Nodes (N).C, N) and then Below (T.Nodes (N).D, N)
                  and then (T.Nodes (N).Next = 0 or else T.Nodes (N).Next in N + 1 .. T.Count)));

   --  A new node, with children already made; Id 0 when the arena is full.
   procedure Add (T : in out Tree; N : Node; Id : out Node_Id)
   with Pre  => Well_Formed (T) and then N.Next = 0
                and then N.A <= T.Count and then N.B <= T.Count and then N.C <= T.Count and then N.D <= T.Count,
        Post => Well_Formed (T)
                and then (if Id /= 0 then Id = T.Count'Old + 1 and then T.Count = Id and then T.Nodes (Id) = N
                          else T.Count = T.Count'Old)
                and then (for all K in 1 .. T.Count'Old => T.Nodes (K) = T.Nodes'Old (K));

   --  A node's marks: not its structure, which Well_Formed is about.
   type Mark is (Parens_Mark, Cover_Mark, Static_Mark);

   procedure Set_Mark (T : in out Tree; N : Real_Node; Which : Mark; Value : Boolean)
   with Pre  => Well_Formed (T) and then N <= T.Count,
        Post => Well_Formed (T) and then T.Count = T.Count'Old
                and then (for all K in 1 .. T.Count =>
                            (if K /= N then T.Nodes (K) = T.Nodes'Old (K)))
                and then T.Nodes (N).Kind = T.Nodes'Old (N).Kind
                and then T.Nodes (N).A = T.Nodes'Old (N).A and then T.Nodes (N).B = T.Nodes'Old (N).B
                and then T.Nodes (N).Next = T.Nodes'Old (N).Next
                and then (case Which is
                             when Parens_Mark => T.Nodes (N).Parens = Value,
                             when Cover_Mark  => T.Nodes (N).Cover = Value,
                             when Static_Mark => T.Nodes (N).Static = Value);

   --  Set N's second child to B, made before it.
   procedure Set_B (T : in out Tree; N : Real_Node; B : Node_Id)
   with Pre  => Well_Formed (T) and then N <= T.Count and then B < N,
        Post => Well_Formed (T) and then T.Count = T.Count'Old and then T.Nodes (N).B = B;

   --  Link From's next to To, a later node, the end of a list.
   procedure Link (T : in out Tree; From, To : Real_Node)
   with Pre  => Well_Formed (T) and then From < To and then To <= T.Count and then T.Nodes (From).Next = 0,
        Post => Well_Formed (T) and then T.Count = T.Count'Old;

end Interpres.AST;
