with Interfaces; use Interfaces;
with Interpres.Literals;
with Interpres.Numbers;
with Interpres.Doubles;
with Interpres.UTF8;
with Interpres.UTF16; use Interpres.UTF16;

package body Interpres.Compiler with SPARK_Mode => Off is

   ------------------------------------------------------------------------
   --  Scopes and names
   ------------------------------------------------------------------------

   type Scope_Kind is (Script_Scope, Function_Scope, Block_Scope);
   type Name_Kind is (N_Var, N_Let, N_Const, N_Param, N_Function, N_Class, N_Callee, N_Arguments, N_Import);

   Max_Scopes : constant := 2**17;
   Max_Names  : constant := 2**19;

   type Scope_Rec is record
      Kind        : Scope_Kind := Block_Scope;
      Parent      : Natural := 0;
      Func        : Natural := 0;         --  its function's scope (itself for one)
      First_Name  : Natural := 0;
      Has_Context : Boolean := False;
      Ctx_Count   : Natural := 0;
      Node        : Node_Id := 0;
      Strict      : Boolean := False;
      Arrow       : Boolean := False;
      Info        : Natural := 0;         --  a function scope's Function_Info
      Registers   : Natural := 0;         --  a function scope's register count
      Uses_Arguments : Boolean := False;
   end record;

   type Name_Rec is record
      Name     : Atom := 0;
      Kind     : Name_Kind := N_Var;
      Scope    : Natural := 0;
      Captured : Boolean := False;
      Reg      : Natural := 0;
      Slot     : Natural := 0;
      Ready_At : Natural := 0;       --  a let, const or class: a read before this position may be too early
      Placed   : Boolean := False;   --  a simple parameter: its register is its position
      Next     : Natural := 0;
      Import_Of  : Natural := 0;     --  an import: the hidden name holding its module's namespace
      Import_Key : Atom := 0;        --  ... and the export it reads (0: the namespace itself)
   end record;

   type Scope_Array is array (1 .. Max_Scopes) of Scope_Rec;
   type Name_Array is array (1 .. Max_Names) of Name_Rec;
   pragma Suppress_Initialization (Scope_Array);
   pragma Suppress_Initialization (Name_Array);
   type Node_Scopes is array (1 .. Max_Nodes) of Natural;
   pragma Suppress_Initialization (Node_Scopes);

   Scopes      : Scope_Array;
   Scope_Count : Natural := 0;
   Names       : Name_Array;
   Name_Count  : Natural := 0;
   Scope_Of    : Node_Scopes;      --  a function, block, for, switch or catch node's scope
   Catch_Scope : Node_Scopes;      --  a try node's catch clause scope
   Inst_Scope  : Node_Scopes;      --  a class's instance field initialiser scope
   Static_Scope : Node_Scopes;     --  ... and its static one
   Private_Class : Node_Scopes;    --  a private name's class (the one that declares it)

   --  The classes around the node being resolved, innermost last.
   Max_Class_Depth : constant := 64;
   type Class_Array is array (1 .. Max_Class_Depth) of Node_Id;
   Class_Stack : Class_Array := [others => 0];
   Class_Top   : Natural := 0;

   --  The compilation's inputs, kept for the nested routines.
   type Text_Access is access constant Text;
   type Tree_Access is access constant Tree;
   type Store_Access is access all Store;
   type Program_Access is access all Program;
   Src : Text_Access;
   Tr  : Tree_Access;
   Hp  : Store_Access;
   Pg  : Program_Access;

   Global_Vars : Natural := 0;   --  a scope outside every chain: the script's var names
   Is_Module   : Boolean := False;
   Default_Atom : Atom := 0;     --  a module's hidden binding for export default

   Failed     : Boolean := False;
   Fail_Kind  : Compile_Status := Ok;
   Fail_Pos   : Natural := 0;
   Fail_Why   : String (1 .. 200);
   Fail_Last  : Natural := 0;

   procedure Fail (K : Compile_Status; N : Node_Id; Why : String) is
   begin
      if not Failed then
         Failed := True;
         Fail_Kind := K;
         Fail_Pos := (if N in 1 .. Tr.Count then Tr.Nodes (N).First else 0);
         Fail_Last := Natural'Min (Why'Length, Fail_Why'Length);
         Fail_Why (1 .. Fail_Last) := Why (Why'First .. Why'First + Fail_Last - 1);
      end if;
   end Fail;

   function Nd (N : Node_Id) return Node is (if N in 1 .. Tr.Count then Tr.Nodes (N) else (others => <>));
   function Kind (N : Node_Id) return Node_Kind is (Nd (N).Kind);

   --  The text of node N's source bytes.
   --  A name with its escapes (\uXXXX, \u{X}) put as what they stand for.
   function Unescaped (T : String) return String is
      R : String (1 .. T'Length);
      N : Natural := 0;
      K : Positive := T'First;

      procedure Add (B : Natural) is
      begin
         N := N + 1;
         R (N) := Character'Val (B);
      end Add;
   begin
      while K <= T'Last loop
         if T (K) = '\' and then K + 2 <= T'Last then
            declare
               C     : Natural := 0;
               Brace : constant Boolean := T (K + 2) = '{';
               Last  : Natural := K + (if Brace then 2 else 1);
            begin
               while Last < T'Last and then (Brace or else Last < K + 5)
                 and then T (Last + 1) in '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' and then C <= 16#10FFFF#
               loop
                  Last := Last + 1;
                  C := C * 16 + (case T (Last) is
                                    when '0' .. '9' => Character'Pos (T (Last)) - 48,
                                    when 'a' .. 'f' => Character'Pos (T (Last)) - 87,
                                    when others => Character'Pos (T (Last)) - 55);
               end loop;
               if C < 16#80# then
                  Add (C);
               elsif C < 16#800# then
                  Add (16#C0# + C / 64);
                  Add (16#80# + C mod 64);
               elsif C < 16#1_0000# then
                  Add (16#E0# + C / 4096);
                  Add (16#80# + C / 64 mod 64);
                  Add (16#80# + C mod 64);
               elsif C <= 16#10FFFF# then
                  Add (16#F0# + C / 2**18);
                  Add (16#80# + C / 4096 mod 64);
                  Add (16#80# + C / 64 mod 64);
                  Add (16#80# + C mod 64);
               end if;
               K := Last + (if Brace then 2 else 1);
            end;
         else
            Add (Character'Pos (T (K)));
            K := K + 1;
         end if;
      end loop;
      return R (1 .. N);
   end Unescaped;

   function Source_Text (N : Node_Id) return String is
      R : String (1 .. Natural'Max (0, Nd (N).Last - Nd (N).First + 1));
   begin
      for K in R'Range loop
         R (K) := Character'Val (Src (Nd (N).First + K - 1));
      end loop;
      if Nd (N).Kind in Identifier | Private_Identifier and then (for some C of R => C = '\') then
         return Unescaped (R);
      end if;
      return R;
   end Source_Text;

   --  A private name: #x (an identifier with Flag, as a member's key or
   --  after a dot, or a Private_Identifier before in).
   function Is_Private (N : Node_Id) return Boolean is
     (Kind (N) = Private_Identifier or else (Kind (N) = Identifier and then Nd (N).Flag));

   --  A private name's spelling: # and the identifier after it.
   function Private_Text (N : Node_Id) return String is
      F    : constant Positive := Nd (N).First;
      L    : Natural := F;
      Open : Boolean := False;       --  inside \u{ }
   begin
      while L < Src'Last
        and then (Src (L + 1) in Character'Pos ('a') .. Character'Pos ('z') | Character'Pos ('A') .. Character'Pos ('Z')
                    | Character'Pos ('0') .. Character'Pos ('9') | Character'Pos ('_') | Character'Pos ('$')
                  or else Src (L + 1) >= 128
                  or else Src (L + 1) = Character'Pos ('\')
                  or else (Src (L + 1) = Character'Pos ('{') and then Src (L) = Character'Pos ('u')
                           and then L > F and then Src (L - 1) = Character'Pos ('\'))
                  or else (Src (L + 1) = Character'Pos ('}') and then Open))
      loop
         Open := Src (L + 1) /= Character'Pos ('}') and then (Open or else Src (L + 1) = Character'Pos ('{'));
         L := L + 1;
      end loop;
      declare
         R : String (1 .. L - F + 1);
      begin
         for K in R'Range loop
            R (K) := Character'Val (Src (F + K - 1));
         end loop;
         return Unescaped (R);
      end;
   end Private_Text;

   function Name_Of (N : Node_Id) return Atom is
      A : Atom;
   begin
      Intern (Hp.all, Source_Text (N), A);
      return A;
   end Name_Of;

   function Atom_Of (W : String) return Atom is
      A : Atom;
   begin
      Intern (Hp.all, W, A);
      return A;
   end Atom_Of;

   --  An accessor's name: get x, set x.
   function Accessor_Name (Getter : Boolean; Key : Atom) return Atom is
     (Atom_Of ((if Getter then "get " else "set ") & To_UTF8 (Hp.all, Key)));

   procedure New_Scope (K : Scope_Kind; Parent : Natural; N : Node_Id; S : out Natural) is
   begin
      if Scope_Count = Max_Scopes then
         Fail (Too_Large, N, "too many scopes");
         S := 0;
         return;
      end if;
      Scope_Count := Scope_Count + 1;
      S := Scope_Count;
      Scopes (S) := (Kind => K, Parent => Parent, Node => N,
                     Func => (if K /= Block_Scope then S elsif Parent /= 0 then Scopes (Parent).Func else 0),
                     Strict => Parent /= 0 and then Scopes (Parent).Strict,
                     others => <>);
      if N in 1 .. Tr.Count then
         Scope_Of (N) := S;
      end if;
   end New_Scope;

   function Find_In (S : Natural; A : Atom) return Natural is
      K : Natural := Scopes (S).First_Name;
   begin
      while K /= 0 loop
         if Names (K).Name = A then
            return K;
         end if;
         K := Names (K).Next;
      end loop;
      return 0;
   end Find_In;

   procedure Declare_Name (S : Natural; A : Atom; K : Name_Kind; Pos : Natural) is
      Old : constant Natural := Find_In (S, A);
   begin
      if Old /= 0 then
         --  A function declaration wins over a var of the same name; a
         --  parameter stays a parameter.
         if K = N_Function and then Names (Old).Kind in N_Var | N_Callee then
            Names (Old).Kind := N_Function;
         elsif Names (Old).Kind = N_Callee then
            Names (Old).Kind := K;
         end if;
         return;
      end if;
      if Name_Count = Max_Names then
         Fail (Too_Large, 0, "too many names");
         return;
      end if;
      Name_Count := Name_Count + 1;
      Names (Name_Count) := (Name => A, Kind => K, Scope => S, Ready_At => Pos,
                             Next => Scopes (S).First_Name, others => <>);
      Scopes (S).First_Name := Name_Count;
   end Declare_Name;

   --  The names of S are not ready before Position.
   procedure Ready_After (S : Natural; Position : Natural) is
      K : Natural := Scopes (S).First_Name;
   begin
      while K /= 0 loop
         Names (K).Ready_At := Natural'Max (Names (K).Ready_At, Position);
         K := Names (K).Next;
      end loop;
   end Ready_After;

   --  Every name a pattern binds, declared in S as K; ready after Ready, the
   --  end of its initialiser.
   procedure Declare_Pattern (P : Node_Id; S : Natural; K : Name_Kind; Ready : Natural := 0) is
   begin
      case Kind (P) is
         when Identifier =>
            Declare_Name (S, Name_Of (P), K, Natural'Max (Nd (P).First, Ready));
         when Assignment_Expression =>
            Declare_Pattern (Nd (P).A, S, K, Ready);
         when Spread_Element =>
            Declare_Pattern (Nd (P).A, S, K, Ready);
         when Array_Expression =>
            declare
               E : Node_Id := Nd (P).A;
            begin
               while E /= 0 loop
                  if Kind (E) /= Hole then
                     Declare_Pattern (E, S, K, Ready);
                  end if;
                  E := Nd (E).Next;
               end loop;
            end;
         when Object_Expression =>
            declare
               E : Node_Id := Nd (P).A;
            begin
               while E /= 0 loop
                  if Kind (E) = Spread_Element then
                     Declare_Pattern (Nd (E).A, S, K, Ready);
                  elsif Nd (E).Var = Shorthand and then Nd (E).B = 0 then
                     Declare_Pattern (Nd (E).A, S, K, Ready);
                  else
                     Declare_Pattern (Nd (E).B, S, K, Ready);
                  end if;
                  E := Nd (E).Next;
               end loop;
            end;
         when others =>
            null;
      end case;
   end Declare_Pattern;

   --  var declarations anywhere in the statement N (not in nested
   --  functions), declared in the function scope F.
   procedure Hoist_Vars (N : Node_Id; F : Natural) is
      procedure List (First : Node_Id) is
         E : Node_Id := First;
      begin
         while E /= 0 loop
            Hoist_Vars (E, F);
            E := Nd (E).Next;
         end loop;
      end List;
   begin
      case Kind (N) is
         when Var_Declaration =>
            if Nd (N).Var = Var then
               declare
                  D : Node_Id := Nd (N).A;
               begin
                  while D /= 0 loop
                     if Scopes (F).Kind /= Script_Scope then
                        Declare_Pattern (Nd (D).A, F, N_Var);
                     elsif Global_Vars /= 0 then
                        Declare_Pattern (Nd (D).A, Global_Vars, N_Var);
                     end if;
                     D := Nd (D).Next;
                  end loop;
               end;
            end if;
         when If_Statement =>
            Hoist_Vars (Nd (N).B, F);
            Hoist_Vars (Nd (N).C, F);
         when For_Statement =>
            Hoist_Vars (Nd (N).A, F);
            Hoist_Vars (Nd (N).D, F);
         when For_In_Statement | For_Of_Statement =>
            Hoist_Vars (Nd (N).A, F);
            Hoist_Vars (Nd (N).D, F);
         when While_Statement | Do_While_Statement | With_Statement =>
            Hoist_Vars (Nd (N).D, F);
         when Try_Statement =>
            Hoist_Vars (Nd (N).A, F);
            Hoist_Vars (Nd (N).C, F);
            Hoist_Vars (Nd (N).D, F);
         when Block =>
            List (Nd (N).A);
         when Labeled_Statement =>
            Hoist_Vars (Nd (N).B, F);
         when Export_Named =>
            Hoist_Vars (Nd (N).A, F);
         when Switch_Statement =>
            declare
               C : Node_Id := Nd (N).B;
            begin
               while C /= 0 loop
                  List (Nd (C).B);
                  C := Nd (C).Next;
               end loop;
            end;
         when others =>
            null;
      end case;
   end Hoist_Vars;

   --  The let, const, class and function declarations of a statement
   --  list, in scope S (functions only when Functions).
   function Key_Atom (K : Node_Id) return Atom;

   --  The hidden name of an import declaration's namespace.
   function Import_Atom (D : Node_Id) return Atom is
     (Atom_Of ("*import" & Node_Id'Image (D)));

   --  An import declaration's names: each reads its module's namespace.
   procedure Declare_Imports (D : Node_Id; S : Natural) is
      Hidden : constant Atom := Import_Atom (D);
      Sp     : Node_Id := Nd (D).A;
      K      : Natural;
   begin
      Declare_Name (S, Hidden, N_Const, 0);
      K := Find_In (S, Hidden);
      while Sp /= 0 loop
         declare
            Local : constant Atom := Name_Of (Nd (Sp).B);
         begin
            if Find_In (S, Local) /= 0 then
               Fail (Early_Error, Sp, "Identifier '" & Source_Text (Nd (Sp).B) & "' has already been declared");
               return;
            end if;
            Declare_Name (S, Local, N_Import, 0);
            Names (Name_Count).Import_Of := K;
            Names (Name_Count).Import_Key :=
              (case Nd (Sp).Var is
                  when Namespace => 0,
                  when Default_Case => Atom_Of ("default"),
                  when others => Key_Atom (Nd (Sp).A));
         end;
         Sp := Nd (Sp).Next;
      end loop;
   end Declare_Imports;

   procedure Declare_Lexical (First : Node_Id; S : Natural; Functions : Boolean) is
      E : Node_Id := First;
   begin
      while E /= 0 loop
         case Kind (E) is
            when Var_Declaration =>
               if Nd (E).Var in Let | Const then
                  declare
                     D : Node_Id := Nd (E).A;
                  begin
                     while D /= 0 loop
                        Declare_Pattern (Nd (D).A, S, (if Nd (E).Var = Let then N_Let else N_Const), Nd (D).Last);
                        D := Nd (D).Next;
                     end loop;
                  end;
               end if;
            when Class_Declaration =>
               Declare_Name (S, Name_Of (Nd (E).A), N_Class, Nd (E).Last);
            when Function_Declaration =>
               if Functions and then Nd (E).A /= 0 then
                  Declare_Name (S, Name_Of (Nd (E).A), N_Function, Nd (E).First);
               end if;
            when Export_Named =>
               if Nd (E).A /= 0 then
                  declare
                     D : constant Node_Id := Nd (E).A;
                  begin
                     case Kind (D) is
                        when Var_Declaration =>
                           if Nd (D).Var in Let | Const then
                              declare
                                 DD : Node_Id := Nd (D).A;
                              begin
                                 while DD /= 0 loop
                                    Declare_Pattern (Nd (DD).A, S, (if Nd (D).Var = Let then N_Let else N_Const),
                                                     Nd (DD).Last);
                                    DD := Nd (DD).Next;
                                 end loop;
                              end;
                           end if;
                        when Class_Declaration =>
                           Declare_Name (S, Name_Of (Nd (D).A), N_Class, Nd (D).Last);
                        when Function_Declaration =>
                           Declare_Name (S, Name_Of (Nd (D).A), N_Function, Nd (D).First);
                        when others =>
                           null;
                     end case;
                  end;
               end if;
            when Export_Default =>
               declare
                  D : constant Node_Id := Nd (E).A;
               begin
                  if Kind (D) = Function_Declaration then
                     Declare_Name (S, (if Nd (D).A /= 0 then Name_Of (Nd (D).A) else Default_Atom), N_Function,
                                   Nd (D).First);
                  elsif Kind (D) = Class_Declaration and then Nd (D).A /= 0 then
                     Declare_Name (S, Name_Of (Nd (D).A), N_Class, Nd (D).Last);
                  else
                     Declare_Name (S, Default_Atom, N_Const, Nd (E).Last);
                  end if;
               end;
            when Import_Declaration =>
               Declare_Imports (E, S);
            when others =>
               null;
         end case;
         E := Nd (E).Next;
      end loop;
   end Declare_Lexical;

   function Lookup (S0 : Natural; A : Atom) return Natural is
      S : Natural := S0;
   begin
      while S /= 0 loop
         declare
            K : constant Natural := Find_In (S, A);
         begin
            if K /= 0 then
               return K;
            end if;
         end;
         S := Scopes (S).Parent;
      end loop;
      return 0;
   end Lookup;

   --  The nearest function (not arrow) scope: where this and arguments live.
   function This_Function (S0 : Natural) return Natural is
      S : Natural := Scopes (S0).Func;
   begin
      while S /= 0 and then Scopes (S).Arrow loop
         S := Scopes (Scopes (S).Parent).Func;
      end loop;
      return S;
   end This_Function;

   --  The directive prologue of a statement list holds "use strict".
   function Has_Use_Strict (First : Node_Id) return Boolean is
      E : Node_Id := First;
   begin
      while E /= 0 and then Kind (E) = Expression_Statement and then Kind (Nd (E).A) = String_Literal loop
         if Source_Text (Nd (E).A) in """use strict""" | "'use strict'" and then not Nd (Nd (E).A).Parens then
            return True;
         end if;
         E := Nd (E).Next;
      end loop;
      return False;
   end Has_Use_Strict;

   ------------------------------------------------------------------------
   --  Pass 1: resolve
   ------------------------------------------------------------------------

   procedure Resolve (N : Node_Id; S : Natural);

   --  The class that declares the private name R: the innermost class
   --  around it with a member of that name.
   procedure Bind_Private (R : Node_Id) is
      T : constant String := Private_Text (R);
   begin
      for K in reverse 1 .. Class_Top loop
         declare
            M : Node_Id := Nd (Class_Stack (K)).C;
         begin
            while M /= 0 loop
               if Is_Private (Nd (M).A) and then Private_Text (Nd (M).A) = T then
                  Private_Class (R) := Class_Stack (K);
                  return;
               end if;
               M := Nd (M).Next;
            end loop;
         end;
      end loop;
      Fail (Early_Error, R, "Private field '" & T & "' must be declared in an enclosing class");
   end Bind_Private;

   procedure Resolve_List (First : Node_Id; S : Natural) is
      E : Node_Id := First;
   begin
      while E /= 0 and then not Failed loop
         Resolve (E, S);
         E := Nd (E).Next;
      end loop;
   end Resolve_List;

   procedure Reference (N : Node_Id; S : Natural) is
      A : constant Atom := Name_Of (N);
      K : constant Natural := Lookup (S, A);
   begin
      if K /= 0 then
         if Scopes (Names (K).Scope).Func /= Scopes (S).Func then
            if Names (K).Kind = N_Import then
               Names (Names (K).Import_Of).Captured := True;
            else
               Names (K).Captured := True;
            end if;
         end if;
      elsif Source_Text (N) = "arguments" then
         declare
            F : constant Natural := This_Function (S);
         begin
            if F /= 0 and then Scopes (F).Kind = Function_Scope then
               Scopes (F).Uses_Arguments := True;
               Declare_Name (F, A, N_Arguments, 0);
               if Scopes (F).Func /= Scopes (S).Func then
                  Names (Find_In (F, A)).Captured := True;
               end if;
            end if;
         end;
      end if;
   end Reference;

   --  A pattern as a target: its defaults and computed keys are
   --  expressions, its names references.
   procedure Resolve_Pattern (P : Node_Id; S : Natural) is
   begin
      case Kind (P) is
         when Identifier =>
            Reference (P, S);
         when Assignment_Expression =>
            Resolve_Pattern (Nd (P).A, S);
            Resolve (Nd (P).B, S);
         when Spread_Element =>
            Resolve_Pattern (Nd (P).A, S);
         when Array_Expression =>
            declare
               E : Node_Id := Nd (P).A;
            begin
               while E /= 0 loop
                  if Kind (E) /= Hole then
                     Resolve_Pattern (E, S);
                  end if;
                  E := Nd (E).Next;
               end loop;
            end;
         when Object_Expression =>
            declare
               E : Node_Id := Nd (P).A;
            begin
               while E /= 0 loop
                  if Kind (E) = Spread_Element then
                     Resolve_Pattern (Nd (E).A, S);
                  else
                     if Nd (E).Flag then
                        Resolve (Nd (E).A, S);
                     end if;
                     if Nd (E).Var = Shorthand and then Nd (E).B = 0 then
                        Reference (Nd (E).A, S);
                     else
                        Resolve_Pattern (Nd (E).B, S);
                     end if;
                  end if;
                  E := Nd (E).Next;
               end loop;
            end;
         when others =>
            Resolve (P, S);
      end case;
   end Resolve_Pattern;

   procedure Resolve_Function (N : Node_Id; S : Natural) is
      F      : Natural;
      Body_N : constant Node_Id := Nd (N).C;
      Params : constant Node_Id := Nd (N).B;
   begin
      New_Scope (Function_Scope, S, N, F);
      if F = 0 then
         return;
      end if;
      Scopes (F).Arrow := Kind (N) = Arrow_Function;
      if Kind (Body_N) = Block and then Has_Use_Strict (Nd (Body_N).A) then
         Scopes (F).Strict := True;
      end if;
      if Params /= 0 then
         declare
            P : Node_Id := Nd (Params).A;
         begin
            while P /= 0 loop
               Declare_Pattern (P, F, N_Param);
               P := Nd (P).Next;
            end loop;
         end;
      end if;
      if Kind (Body_N) = Block then
         Hoist_Vars (Body_N, F);
         Declare_Lexical (Nd (Body_N).A, F, True);
      end if;
      if Kind (N) = Function_Expression and then Nd (N).A /= 0 then
         Declare_Name (F, Name_Of (Nd (N).A), N_Callee, 0);
      end if;
      if Params /= 0 then
         declare
            P : Node_Id := Nd (Params).A;
         begin
            while P /= 0 loop
               Resolve_Pattern (P, F);
               P := Nd (P).Next;
            end loop;
         end;
      end if;
      if Kind (Body_N) = Block then
         Resolve_List (Nd (Body_N).A, F);
      else
         Resolve (Body_N, F);
      end if;
   end Resolve_Function;

   procedure Resolve_Block (N : Node_Id; First : Node_Id; S : Natural) is
      B : Natural;
   begin
      New_Scope (Block_Scope, S, N, B);
      if B = 0 then
         return;
      end if;
      Declare_Lexical (First, B, True);
      Resolve_List (First, B);
   end Resolve_Block;

   procedure Resolve (N : Node_Id; S : Natural) is
      X : constant Node := Nd (N);
   begin
      if N = 0 or else Failed then
         return;
      end if;
      case X.Kind is
         when Identifier =>
            Reference (N, S);
         when Function_Declaration | Function_Expression | Arrow_Function =>
            if X.Async and then X.Flag and then X.Kind /= Arrow_Function then
               Fail (Unsupported, N, "async generators are not supported yet");
               return;
            end if;
            Resolve_Function (N, S);
         when Block =>
            Resolve_Block (N, X.A, S);
         when Var_Declaration =>
            declare
               D : Node_Id := X.A;
            begin
               while D /= 0 loop
                  Resolve_Pattern (Nd (D).A, S);
                  Resolve (Nd (D).B, S);
                  D := Nd (D).Next;
               end loop;
            end;
         when For_Statement | For_In_Statement | For_Of_Statement =>
            declare
               H : Natural;
            begin
               New_Scope (Block_Scope, S, N, H);
               if Kind (X.A) = Var_Declaration and then Nd (X.A).Var in Let | Const then
                  Declare_Lexical (X.A, H, False);
                  if X.Kind /= For_Statement then
                     Ready_After (H, Nd (X.B).Last);      --  not in what is walked
                  end if;
               end if;
               if Kind (X.A) = Var_Declaration then
                  Resolve (X.A, H);
               elsif X.Kind /= For_Statement then
                  Resolve_Pattern (X.A, H);
               else
                  Resolve (X.A, H);
               end if;
               Resolve (X.B, H);
               Resolve (X.C, H);
               Resolve (X.D, H);
            end;
         when Try_Statement =>
            Resolve (X.A, S);
            if X.C /= 0 then
               declare
                  C : Natural;
               begin
                  New_Scope (Block_Scope, S, 0, C);
                  Catch_Scope (N) := C;
                  if X.B /= 0 then
                     Declare_Pattern (X.B, C, N_Let);
                     Resolve_Pattern (X.B, C);
                  end if;
                  Resolve (X.C, C);
               end;
            end if;
            Resolve (X.D, S);
         when Switch_Statement =>
            Resolve (X.A, S);
            declare
               B : Natural;
               C : Node_Id := X.B;
            begin
               New_Scope (Block_Scope, S, N, B);
               while C /= 0 loop
                  Declare_Lexical (Nd (C).B, B, True);
                  C := Nd (C).Next;
               end loop;
               Ready_After (B, Natural'Last);      --  a case may have passed over it
               C := X.B;
               while C /= 0 loop
                  Resolve (Nd (C).A, B);
                  Resolve_List (Nd (C).B, B);
                  C := Nd (C).Next;
               end loop;
            end;
         when Labeled_Statement =>
            Resolve (X.B, S);
         when Break_Statement | Continue_Statement | Empty_Statement | Debugger_Statement
            | Number_Literal | String_Literal | Boolean_Literal | Null_Literal | Regexp_Literal
            | Hole =>
            null;
         when Private_Identifier =>
            Bind_Private (N);
         when This_Expression =>
            declare
               F : constant Natural := This_Function (S);
            begin
               null;
               pragma Unreferenced (F);
            end;
         when Member_Expression =>
            Resolve (X.A, S);
            if X.Var = Computed then
               Resolve (X.B, S);
            elsif Is_Private (X.B) then
               Bind_Private (X.B);
            end if;
         when Property =>
            if X.Flag then
               Resolve (X.A, S);
            end if;
            if X.Var = Shorthand and then X.B = 0 then
               Reference (X.A, S);
            else
               Resolve (X.B, S);
            end if;
         when Assignment_Expression =>
            if Kind (X.A) in Object_Expression | Array_Expression then
               Resolve_Pattern (X.A, S);
            else
               Resolve (X.A, S);
            end if;
            Resolve (X.B, S);
         when Class_Declaration | Class_Expression =>
            declare
               CS, FI, FS : Natural;
               M          : Node_Id := X.C;
            begin
               if Class_Top = Max_Class_Depth then
                  Fail (Too_Large, N, "classes nested too deep");
                  return;
               end if;
               New_Scope (Block_Scope, S, N, CS);
               Scopes (CS).Strict := True;
               if X.A /= 0 then
                  Declare_Name (CS, Name_Of (X.A), N_Const, Nd (N).Last);
               end if;
               Resolve (X.B, CS);
               New_Scope (Function_Scope, CS, 0, FI);
               Scopes (FI).Strict := True;
               Inst_Scope (N) := FI;
               New_Scope (Function_Scope, CS, 0, FS);
               Scopes (FS).Strict := True;
               Static_Scope (N) := FS;
               Class_Top := Class_Top + 1;
               Class_Stack (Class_Top) := N;
               while M /= 0 and then not Failed loop
                  if Is_Private (Nd (M).A) then
                     Private_Class (Nd (M).A) := N;
                  end if;
                  case Kind (M) is
                     when Method_Definition =>
                        if Nd (M).Flag then
                           Resolve (Nd (M).A, CS);
                        end if;
                        Resolve (Nd (M).B, CS);
                     when Field_Definition =>
                        if Nd (M).Flag then
                           Resolve (Nd (M).A, CS);
                        end if;
                        Resolve (Nd (M).B, (if Nd (M).Static then FS else FI));
                     when Static_Block =>
                        Resolve_Block (M, Nd (M).A, FS);
                     when others =>
                        null;
                  end case;
                  M := Nd (M).Next;
               end loop;
               Class_Top := Class_Top - 1;
            end;
         when With_Statement =>
            Fail (Unsupported, N, "with is not supported");
         when Await_Expression | Yield_Expression =>
            Resolve (X.A, S);
         when Import_Call =>
            Resolve (X.A, S);
            if X.B /= 0 then
               Resolve (X.B, S);
            end if;
         when Import_Declaration | Export_All =>
            if not Is_Module then
               Fail (Early_Error, N, "Cannot use import statement outside a module");
            end if;
         when Export_Named =>
            if not Is_Module then
               Fail (Early_Error, N, "Unexpected token 'export'");
            elsif X.A /= 0 then
               Resolve (X.A, S);
            end if;
         when Export_Default =>
            if not Is_Module then
               Fail (Early_Error, N, "Unexpected token 'export'");
            else
               Resolve (X.A, S);
            end if;
         when Super_Expression =>
            null;
         when Tagged_Template =>
            Fail (Unsupported, N, "tagged templates are not supported yet");
         when Template_Literal =>
            declare
               P : Node_Id := X.A;
            begin
               while P /= 0 loop
                  Resolve (Nd (P).A, S);
                  P := Nd (P).Next;
               end loop;
            end;
         when Interpres.AST.Program =>
            Resolve_List (X.A, S);
         when others =>
            --  The rest have expression or statement children, or lists
            --  of them, in A .. D: each resolved, lists followed.
            declare
               procedure Child (C : Node_Id) is
                  E : Node_Id := C;
               begin
                  while E /= 0 loop
                     Resolve (E, S);
                     E := Nd (E).Next;
                  end loop;
               end Child;
            begin
               if X.Kind in Call_Expression | New_Expression | Array_Expression | Object_Expression
                  | Sequence_Expression | Switch_Case
               then
                  if X.Kind in Call_Expression | New_Expression then
                     Resolve (X.A, S);
                     Child (X.B);
                  else
                     Child (X.A);
                     if X.Kind = Switch_Case then
                        Child (X.B);
                     end if;
                  end if;
               else
                  Resolve (X.A, S);
                  Resolve (X.B, S);
                  Resolve (X.C, S);
                  Resolve (X.D, S);
               end if;
            end;
      end case;
   end Resolve;

   --  Registers and slots: a captured name gets a slot in its scope's
   --  context; the rest a register of its function. Parameters come first.
   procedure Place_Names is
   begin
      --  Parameters first, in order: register K - 1 for the K-th.
      for S in 1 .. Scope_Count loop
         if Scopes (S).Kind = Function_Scope then
            declare
               Params : constant Node_Id := Nd (Nd (Scopes (S).Node).B).A;
               P      : Node_Id := Params;
               K      : Natural := 0;
            begin
               while P /= 0 loop
                  if Kind (P) = Identifier then
                     declare
                        Nm : constant Natural := Find_In (S, Name_Of (P));
                     begin
                        if Nm /= 0 then
                           Names (Nm).Reg := K;     --  the last of a repeated name wins
                           Names (Nm).Placed := True;
                        end if;
                     end;
                  end if;
                  K := K + 1;
                  P := Nd (P).Next;
               end loop;
               Scopes (S).Registers := K;
            end;
         end if;
      end loop;
      for K in 1 .. Name_Count loop
         declare
            S : constant Natural := Names (K).Scope;
            F : constant Natural := Scopes (S).Func;
         begin
            if Names (K).Captured then
               Scopes (S).Has_Context := True;
               Names (K).Slot := Scopes (S).Ctx_Count;
               Scopes (S).Ctx_Count := Scopes (S).Ctx_Count + 1;
            end if;
            --  Every name also has a register (a parameter's raw argument;
            --  the rest, for when it is not captured).
            if F /= 0 and then not Names (K).Placed then
               Names (K).Reg := Scopes (F).Registers;
               Scopes (F).Registers := Scopes (F).Registers + 1;
            end if;
         end;
      end loop;
   end Place_Names;

   ------------------------------------------------------------------------
   --  Pass 2: emit
   ------------------------------------------------------------------------

   Last_Label : Natural := 0;   --  the last instruction a jump goes to

   procedure Emit (Code : Op; A : Integer := 0; B : Integer := 0; C : Natural := 0; N : Node_Id := 0) is
   begin
      --  A store then a pop, when nothing jumps to the pop: one instruction.
      if Code = Pop and then Pg.Code_Count > 0 and then Pg.Code (Pg.Code_Count).Code = Store_Local
        and then Last_Label /= Pg.Code_Count + 1
      then
         Pg.Code (Pg.Code_Count).Code := Put_Local;
         return;
      end if;
      if Pg.Code_Count = Max_Code then
         Fail (Too_Large, N, "the program is too large");
         return;
      end if;
      Pg.Code_Count := Pg.Code_Count + 1;
      Pg.Code (Pg.Code_Count) := (Code => Code, A => A, B => B, C => C,
                                  Pos => (if N in 1 .. Tr.Count then Tr.Nodes (N).First else 0), others => <>);
   end Emit;

   function Here return Natural is (Pg.Code_Count + 1);

   --  Here, as a jump target.
   function Label_Here return Natural is
   begin
      Last_Label := Natural'Max (Last_Label, Pg.Code_Count + 1);
      return Pg.Code_Count + 1;
   end Label_Here;

   procedure Patch (At_Instr : Natural; Target : Natural) is
   begin
      Last_Label := Natural'Max (Last_Label, Target);
      if At_Instr in 1 .. Pg.Code_Count then
         Pg.Code (At_Instr).A := Target;
      end if;
   end Patch;

   function New_Cache return Natural is
   begin
      Pg.Cache_Count := Pg.Cache_Count + 1;
      return Pg.Cache_Count;
   end New_Cache;

   procedure Emit_Number (Bits : Unsigned_64; N : Node_Id) is
   begin
      if Pg.Const_Count = Max_Constants then
         Fail (Too_Large, N, "too many constants");
         return;
      end if;
      Pg.Const_Count := Pg.Const_Count + 1;
      Pg.Consts (Pg.Const_Count) := Bits;
      Emit (Push_Number, Pg.Const_Count, N => N);
   end Emit_Number;

   procedure Emit_String (Text_Of : String; N : Node_Id) is
      A : Atom;
   begin
      Intern (Hp.all, Text_Of, A);
      Emit (Push_String, A, N => N);
   end Emit_String;

   --  Break and continue targets, innermost last.
   type Target_Kind is (Loop_Target, Switch_Target, Label_Target, Try_Target, Context_Target, Iterator_Target,
                        Finally_Target);
   type Jump_Target is record
      Kind       : Target_Kind := Loop_Target;
      Label      : Atom := 0;
      Breaks     : Natural := 0;   --  a chain of Jump instructions to patch (through their B)
      Continues  : Natural := 0;
      Cont_At    : Natural := 0;   --  the continue target, when known
      Finally_N  : Node_Id := 0;   --  a finally block to run on the way out
      Scope      : Natural := 0;
   end record;
   Max_Targets : constant := 512;
   type Target_Stack is array (1 .. Max_Targets) of Jump_Target;
   Targets     : Target_Stack;
   Target_Top  : Natural := 0;
   Pending_Label : Atom := 0;     --  a label for the loop about to begin

   procedure Push_Target (T : Jump_Target) is
   begin
      if Target_Top = Max_Targets then
         Fail (Too_Large, 0, "nesting too deep");
         return;
      end if;
      Target_Top := Target_Top + 1;
      Targets (Target_Top) := T;
   end Push_Target;

   --  Patch a chain of jumps (linked through B) to Target.
   procedure Patch_Chain (First : Natural; Target : Natural) is
      K : Natural := First;
   begin
      if First /= 0 then
         Last_Label := Natural'Max (Last_Label, Target);
      end if;
      while K /= 0 loop
         declare
            Next : constant Natural := Pg.Code (K).B;
         begin
            Pg.Code (K).A := Target;
            Pg.Code (K).B := 0;
            K := Next;
         end;
      end loop;
   end Patch_Chain;

   ------------------------------------------------------------------------
   --  Names: load and store
   ------------------------------------------------------------------------

   --  The number of contexts from scope S0 up to (not including) the
   --  scope that declares name K.
   function Depth_To (S0 : Natural; K : Natural) return Natural is
      S : Natural := S0;
      D : Natural := 0;
   begin
      while S /= 0 and then S /= Names (K).Scope loop
         if Scopes (S).Has_Context then
            D := D + 1;
         end if;
         S := Scopes (S).Parent;
      end loop;
      return D;
   end Depth_To;

   function Needs_Check (K : Natural; S : Natural; N : Node_Id) return Boolean is
     (Names (K).Kind in N_Let | N_Const | N_Class
      and then (Scopes (Names (K).Scope).Func /= Scopes (S).Func or else Nd (N).First <= Names (K).Ready_At));

   procedure Emit_Load_Name (N : Node_Id; S : Natural) is
      A : constant Atom := Name_Of (N);
      K : constant Natural := Lookup (S, A);
   begin
      if K /= 0 and then Names (K).Kind = N_Import then
         declare
            H : constant Natural := Names (K).Import_Of;
         begin
            if Names (H).Captured then
               Emit (Load_Ctx, Depth_To (S, H), Names (H).Slot, N => N);
            else
               Emit (Load_Local, Names (H).Reg, N => N);
            end if;
            if Names (K).Import_Key /= 0 then
               Emit (Get_Named, Names (K).Import_Key, 0, New_Cache, N);
            end if;
         end;
      elsif K = 0 then
         if Source_Text (N) = "undefined" then
            Emit (Push_Undefined, N => N);
         else
            Emit (Load_Global, A, 0, New_Cache, N);
         end if;
      elsif Names (K).Kind = N_Callee and then not Names (K).Captured then
         Emit (Load_Callee, N => N);
      elsif Names (K).Captured then
         Emit (Load_Ctx, Depth_To (S, K), Names (K).Slot, N => N);
         if Needs_Check (K, S, N) then
            Emit (Check_Ctx, 0, 0, A, N);
         end if;
      else
         Emit (Load_Local, Names (K).Reg, N => N);
         if Needs_Check (K, S, N) then
            Emit (Check_Local, Names (K).Reg, A, N => N);
         end if;
      end if;
   end Emit_Load_Name;

   --  Store the top of the stack (kept) in the name A. Init: a
   --  declaration's own store (no const or TDZ check).
   procedure Emit_Store_Atom (A : Atom; S : Natural; N : Node_Id; Init : Boolean) is
      K : constant Natural := Lookup (S, A);
      procedure Check is
      begin
         if not Init and then Needs_Check (K, S, N) then
            if Names (K).Captured then
               Emit (Load_Ctx, Depth_To (S, K), Names (K).Slot, N => N);
               Emit (Check_Ctx, 0, 0, A, N);
            else
               Emit (Load_Local, Names (K).Reg, N => N);
               Emit (Check_Local, Names (K).Reg, A, N => N);
            end if;
            Emit (Pop);
         end if;
      end Check;
   begin
      if K = 0 then
         Emit (Store_Global, A, (if Scopes (S).Strict then 1 else 0), New_Cache, N);
      elsif (Names (K).Kind = N_Const and then not Init) or else Names (K).Kind = N_Import then
         Check;
         Emit (Throw_Error, 0, 1, N => N);   --  TypeError: assignment to a constant
      elsif Names (K).Kind = N_Callee and then not Init then
         if Scopes (S).Strict then
            Emit (Throw_Error, 0, 1, N => N);
         end if;   --  sloppy: the assignment is ignored
      else
         Check;
         if Names (K).Captured then
            Emit (Store_Ctx, Depth_To (S, K), Names (K).Slot, N => N);
         else
            Emit (Store_Local, Names (K).Reg, N => N);
         end if;
      end if;
   end Emit_Store_Atom;

   procedure Emit_Store_Name (N : Node_Id; S : Natural; Init : Boolean) is
   begin
      Emit_Store_Atom (Name_Of (N), S, N, Init);
   end Emit_Store_Name;

   ------------------------------------------------------------------------
   --  Expressions
   ------------------------------------------------------------------------

   procedure Expression (N : Node_Id; S : Natural);
   procedure Statement (N : Node_Id; S : Natural);
   procedure Statements (First : Node_Id; S : Natural);
   procedure Function_Value (N : Node_Id; S : Natural; Name : Atom := 0; Closure : Boolean := True);
   --  N, and when it is an anonymous function, named Name (the binding or
   --  key it is given to: 15.1.2 NamedEvaluation).
   procedure Named_Expression (N : Node_Id; S : Natural; Name : Atom);
   procedure Bind_Pattern (P : Node_Id; S : Natural; Init : Boolean);
   procedure Class_Value (N : Node_Id; S : Natural; Given : Atom := 0);

   function Binary_Op (P : Punctuator_Kind) return Op is
     (case P is
         when Plus | Plus_Assign => Add,
         when Minus | Minus_Assign => Sub,
         when Star | Star_Assign => Mul,
         when Slash | Slash_Assign => Div,
         when Percent | Percent_Assign => Modulo,
         when Star_Star | Star_Star_Assign => Exp,
         when Shift_Left | Shift_Left_Assign => Shl,
         when Shift_Right | Shift_Right_Assign => Sar,
         when Shift_Right_Unsigned | Shift_Right_Unsigned_Assign => Shr,
         when Ampersand | Ampersand_Assign => Bit_And,
         when Bar | Bar_Assign => Bit_Or,
         when Caret | Caret_Assign => Bit_Xor,
         when Equal => Eq,
         when Not_Equal => Ne,
         when Strict_Equal => Strict_Eq,
         when Strict_Not_Equal => Strict_Ne,
         when Less => Lt,
         when Greater => Gt,
         when Less_Equal => Le,
         when Greater_Equal => Ge,
         when others => Nop);

   --  A private name's key: its spelling and its class, after a code unit
   --  no string key can start with (so key lists can leave it out).
   function Private_Atom (R : Node_Id) return Atom is
      T   : constant String := Private_Text (R) & Natural'Image (Private_Class (R));
      U   : Unit_Array (1 .. T'Length + 1);
      Sid_V : String_Id;
      A   : Atom;
   begin
      U (1) := 16#FFFF#;
      for K in T'Range loop
         U (K - T'First + 2) := Character'Pos (T (K));
      end loop;
      Make_String (Hp.all, U, Sid_V);
      Intern (Hp.all, Sid_V, A);
      return A;
   end Private_Atom;

   --  The key of a non-computed property: an identifier, a string or a
   --  number literal, as an atom.
   function Key_Atom (K : Node_Id) return Atom is
      A : Atom;
   begin
      if Is_Private (K) then
         return Private_Atom (K);
      end if;
      case Kind (K) is
         when Private_Identifier =>
            return Private_Atom (K);
         when String_Literal =>
            declare
               U      : Unit_Array (1 .. Nd (K).Last - Nd (K).First + 1);
               Count  : Natural;
               Legacy : Boolean;
               R      : Interpres.Literals.Literal_Status;
               Str_Id : String_Id;
            begin
               Interpres.Literals.String_Value (Src.all, Nd (K).First, Nd (K).Last, U, Count, Legacy, R);
               Make_String (Hp.all, U (1 .. Count), Str_Id);
               Intern (Hp.all, Str_Id, A);
               return A;
            end;
         when Number_Literal =>
            --  The canonical text of the number: 1.0 is "1".
            declare
               Bits   : Interpres.Numbers.Double_Bits;
               Legacy : Boolean;
               R      : Interpres.Numbers.Number_Status;
               Img    : String (1 .. 32);
               L      : Natural;
            begin
               Interpres.Numbers.Numeric_Value (Src.all, Nd (K).First, Nd (K).Last, Bits, Legacy, R);
               Interpres.Doubles.Image (Bits, Img, L);
               Intern (Hp.all, Img (1 .. L), A);
               return A;
            end;
         when others =>
            return Name_Of (K);
      end case;
   end Key_Atom;

   procedure String_Literal_Value (N : Node_Id) is
      U      : Unit_Array (1 .. Nd (N).Last - Nd (N).First + 1);
      Count  : Natural;
      Legacy : Boolean;
      R      : Interpres.Literals.Literal_Status;
      Str_Id : String_Id;
      A      : Atom;
      use type Interpres.Literals.Literal_Status;
   begin
      Interpres.Literals.String_Value (Src.all, Nd (N).First, Nd (N).Last, U, Count, Legacy, R);
      if R /= Interpres.Literals.Ok then
         Fail (Bad_Literal, N, "a bad string literal");
         return;
      end if;
      Make_String (Hp.all, U (1 .. Count), Str_Id);
      Intern (Hp.all, Str_Id, A);
      Emit (Push_String, A, N => N);
   end String_Literal_Value;

   --  A template part's cooked text: from its opening ` or } to the ` or
   --  ${ that ends it, escapes decoded, CR LF read as LF.
   procedure Template_Part_Value (N : Node_Id) is
      First : constant Positive := Nd (N).First;
      I     : Positive := First + 1;
   begin
      while I <= Src'Last loop
         exit when Src (I) = Character'Pos ('`');
         exit when Src (I) = Character'Pos ('$') and then I < Src'Last and then Src (I + 1) = Character'Pos ('{');
         if Src (I) = Character'Pos ('\') then
            I := I + 1;
         end if;
         I := I + 1;
      end loop;
      declare
         U      : Unit_Array (1 .. I - First + 1);
         Count  : Natural;
         Legacy : Boolean;
         R      : Interpres.Literals.Literal_Status;
         Str_Id : String_Id;
         A      : Atom;
         Out_N  : Natural := 0;
      begin
         if I <= First + 1 then
            Emit_String ("", N);
            return;
         end if;
         Interpres.Literals.String_Value (Src.all, First, I, U, Count, Legacy, R);
         --  CR LF and CR are LF in a template.
         for K in 1 .. Count loop
            if U (K) = 13 then
               Out_N := Out_N + 1;
               U (Out_N) := 10;
            elsif U (K) = 10 and then K > 1 and then U (K - 1) = 13 then
               null;
            else
               Out_N := Out_N + 1;
               U (Out_N) := U (K);
            end if;
         end loop;
         Make_String (Hp.all, U (1 .. Out_N), Str_Id);
         Intern (Hp.all, Str_Id, A);
         Emit (Push_String, A, N => N);
      end;
   end Template_Part_Value;

   --  Arguments: push each; when one is spread, build an array instead.
   --  Returns the count, or -1 when they were made an array.
   function Has_Spread (First : Node_Id) return Boolean is
      E : Node_Id := First;
   begin
      while E /= 0 loop
         if Kind (E) = Spread_Element then
            return True;
         end if;
         E := Nd (E).Next;
      end loop;
      return False;
   end Has_Spread;

   procedure Arguments (First : Node_Id; S : Natural; Count : out Integer) is
      E : Node_Id := First;
   begin
      Count := 0;
      if Has_Spread (First) then
         Emit (New_Array, 0);
         while E /= 0 loop
            if Kind (E) = Spread_Element then
               Expression (Nd (E).A, S);
               Emit (Array_Spread, N => E);
            else
               Expression (E, S);
               Emit (Array_Append);
            end if;
            E := Nd (E).Next;
         end loop;
         Count := -1;
      else
         while E /= 0 loop
            Expression (E, S);
            Count := Count + 1;
            E := Nd (E).Next;
         end loop;
      end if;
   end Arguments;

   --  Optional chains: the jumps to the chain's end, when a link is null.
   Chain_Jumps : Natural := 0;   --  a chain through B of Jump_If_Nullish

   --  N as a chain element: an optional link jumps to the chain's end.
   procedure Chain_Element (N : Node_Id; S : Natural; Keep_This : Boolean);

   procedure Member_Key (N : Node_Id; S : Natural) is
   begin
      if Nd (N).Var = Computed then
         Expression (Nd (N).B, S);
      end if;
   end Member_Key;

   procedure Emit_Optional_Check (N : Node_Id; Under : Natural := 0) is
   begin
      --  C: how many values under the tested one to drop with it.
      Emit (Jump_If_Nullish, 0, Chain_Jumps, Under, N => N);
      Chain_Jumps := Pg.Code_Count;
   end Emit_Optional_Check;

   --  A member or call in a chain. With Keep_This, a member leaves
   --  [object value] for a call to use.
   procedure Chain_Element (N : Node_Id; S : Natural; Keep_This : Boolean) is
      X : constant Node := Nd (N);
   begin
      case X.Kind is
         when Member_Expression =>
            if X.A = 0 then
               if X.Flag then
                  Emit (Import_Meta, N => N);     --  import.meta
               else
                  Emit (Load_New_Target, N => N);   --  new.target
               end if;
               return;
            end if;
            if Kind (X.A) = Super_Expression then
               --  super.x: looked up from the home object's prototype, with this kept for a call.
               if Keep_This then
                  Emit (Load_This, N => N);
               end if;
               Emit (Load_Super_Proto, N => N);
               if X.Var = Computed then
                  Expression (X.B, S);
                  Emit (Get_Keyed, N => N);
               else
                  Emit (Get_Named, Key_Atom (X.B), 0, New_Cache, N);
               end if;
               return;
            end if;
            if Kind (X.A) in Member_Expression | Call_Expression and then not Nd (X.A).Parens then
               Chain_Element (X.A, S, False);
            else
               Expression (X.A, S);
            end if;
            if X.Flag then
               Emit_Optional_Check (N);
            end if;
            if X.Var = Computed then
               Expression (X.B, S);
               Emit ((if Keep_This then Get_Keyed_Keep else Get_Keyed), N => N);
            else
               Emit ((if Keep_This then Get_Named_Keep else Get_Named), Key_Atom (X.B), 0, New_Cache, N);
            end if;
         when Call_Expression =>
            declare
               Callee : constant Node_Id := X.A;
               Argc   : Integer;
            begin
               if Kind (Callee) = Super_Expression then
                  Arguments (X.B, S, Argc);
                  if Argc < 0 then
                     Emit (Super_Call_Spread, N => N);
                  else
                     Emit (Super_Call, Argc, N => N);
                  end if;
                  return;
               end if;
               if Kind (Callee) = Member_Expression and then not Nd (Callee).Parens and then Nd (Callee).A /= 0 then
                  Chain_Element (Callee, S, True);   --  [o f]
                  if X.Var = Optional then
                     Emit_Optional_Check (N, Under => 1);   --  drops the o under it too
                  end if;
                  Emit (Swap);                       --  [f o]
               else
                  if Kind (Callee) in Member_Expression | Call_Expression and then not Nd (Callee).Parens then
                     Chain_Element (Callee, S, False);
                  else
                     Expression (Callee, S);
                  end if;
                  if X.Var = Optional then
                     Emit_Optional_Check (N);
                  end if;
                  Emit (Push_Undefined);             --  [f undefined]
               end if;
               Arguments (X.B, S, Argc);
               if Argc < 0 then
                  Emit (Call_Spread, N => N);
               else
                  Emit (Call, Argc, N => N);
               end if;
            end;
         when others =>
            Expression (N, S);
      end case;
   end Chain_Element;

   --  A whole chain (member or call): its optional links jump to its end.
   procedure Chain (N : Node_Id; S : Natural) is
      Saved : constant Natural := Chain_Jumps;
   begin
      Chain_Jumps := 0;
      Chain_Element (N, S, False);
      Patch_Chain (Chain_Jumps, Here);
      Chain_Jumps := Saved;
   end Chain;

   --  The target of an assignment, evaluated to the point of storing:
   --  [] for a name, [o] for a.b, [o k] for a[k].
   procedure Target_Base (N : Node_Id; S : Natural) is
   begin
      case Kind (N) is
         when Member_Expression =>
            if Kind (Nd (N).A) in Member_Expression | Call_Expression then
               Chain (Nd (N).A, S);
            else
               Expression (Nd (N).A, S);
            end if;
            Member_Key (N, S);
         when others =>
            null;
      end case;
   end Target_Base;

   --  Store the value on top into the target whose base Target_Base left
   --  under it: leaves the value.
   procedure Target_Store (N : Node_Id; S : Natural) is
      Strict : constant Integer := (if Scopes (S).Strict then 1 else 0);
   begin
      case Kind (N) is
         when Identifier =>
            Emit_Store_Name (N, S, False);
         when Member_Expression =>
            if Nd (N).Var = Computed then
               Emit (Set_Keyed, 0, Strict, N => N);
            else
               Emit (Set_Named, Key_Atom (Nd (N).B), Strict, New_Cache, N);
            end if;
         when others =>
            Fail (Unsupported, N, "this assignment target is not supported");
      end case;
   end Target_Store;

   --  The current value of a target whose base is on the stack, the base kept.
   procedure Target_Load_Keep (N : Node_Id; S : Natural) is
   begin
      case Kind (N) is
         when Identifier =>
            Emit_Load_Name (N, S);
         when Member_Expression =>
            if Nd (N).Var = Computed then
               Emit (Dup2);
               Emit (Get_Keyed, N => N);
            else
               Emit (Dup);
               Emit (Get_Named, Key_Atom (Nd (N).B), 0, New_Cache, N);
            end if;
         when others =>
            null;
      end case;
   end Target_Load_Keep;

   procedure Assignment (N : Node_Id; S : Natural) is
      X : constant Node := Nd (N);
   begin
      if X.Op = Assign then
         if Kind (X.A) in Object_Expression | Array_Expression then
            Expression (X.B, S);
            Emit (Dup);
            Bind_Pattern (X.A, S, False);
            return;
         end if;
         Target_Base (X.A, S);
         if Kind (X.A) = Identifier then
            Named_Expression (X.B, S, Name_Of (X.A));
         else
            Expression (X.B, S);
         end if;
         Target_Store (X.A, S);
      elsif X.Op in And_And_Assign | Or_Or_Assign | Question_Question_Assign then
         Target_Base (X.A, S);
         Target_Load_Keep (X.A, S);
         declare
            J : Natural;
         begin
            Emit ((case X.Op is
                     when And_And_Assign => Jump_If_False_Keep,
                     when Or_Or_Assign => Jump_If_True_Keep,
                     when others => Jump_If_Not_Nullish_Keep), N => N);
            J := Pg.Code_Count;
            Expression (X.B, S);
            Target_Store (X.A, S);
            declare
               Done : Natural;
            begin
               Emit (Jump);
               Done := Pg.Code_Count;
               Patch (J, Here);
               --  The kept value: drop the target's base under it.
               case Kind (X.A) is
                  when Member_Expression =>
                     if Nd (X.A).Var = Computed then
                        Emit (Rot3);
                        Emit (Pop);
                        Emit (Pop);
                     else
                        Emit (Swap);
                        Emit (Pop);
                     end if;
                  when others =>
                     null;
               end case;
               Patch (Done, Here);
            end;
         end;
      else
         Target_Base (X.A, S);
         Target_Load_Keep (X.A, S);
         Expression (X.B, S);
         Emit (Binary_Op (X.Op), N => N);
         Target_Store (X.A, S);
      end if;
   end Assignment;

   --  Discard: the value is not used (a statement, a for's update), so
   --  x++ is ++x.
   procedure Update (N : Node_Id; S : Natural; Discard : Boolean := False) is
      X      : constant Node := Nd (N);
      Step   : constant Op := (if X.Op = Plus_Plus then Inc else Dec);
      Prefix : constant Boolean := X.Var = Interpres.AST.Prefix or else Discard;
   begin
      Target_Base (X.A, S);
      Target_Load_Keep (X.A, S);
      if Prefix then
         Emit (Step, N => N);   --  (Inc and Dec convert to a number themselves)
         Target_Store (X.A, S);
      else
         Emit (To_Numeric, N => N);
         case Kind (X.A) is
            when Identifier =>
               Emit (Dup);
               Emit (Step);
               Target_Store (X.A, S);
               Emit (Pop);
            when Member_Expression =>
               if Nd (X.A).Var = Computed then
                  Emit (Dup);       --  [o k old old]
                  Emit (Rot4);      --  [old o k old]
               else
                  Emit (Dup);       --  [o old old]
                  Emit (Rot3);      --  [old o old]
               end if;
               Emit (Step);
               Target_Store (X.A, S);
               Emit (Pop);
            when others =>
               Fail (Unsupported, N, "this update target is not supported");
         end case;
      end if;
   end Update;

   procedure Object_Literal (N : Node_Id; S : Natural) is
      E : Node_Id := Nd (N).A;
   begin
      Emit (New_Object, N => N);
      while E /= 0 loop
         declare
            P : constant Node := Nd (E);
         begin
            if P.Kind = Spread_Element then
               Expression (P.A, S);
               Emit (Define_Spread, N => E);
            elsif P.Var in Get | Set then
               if P.Flag then
                  Expression (P.A, S);
               end if;
               Function_Value (P.B, S, (if P.Flag then 0 else Accessor_Name (P.Var = Get, Key_Atom (P.A))));
               Pg.Funcs (Pg.Func_Count).Is_Method := True;
               Emit ((if P.Var = Get then Define_Getter else Define_Setter),
                     (if P.Flag then 0 else Integer (Key_Atom (P.A))), N => E);
            else
               declare
                  Is_Proto : constant Boolean :=
                    not P.Flag and then P.Var = Init and then
                    ((Kind (P.A) = Identifier and then Source_Text (P.A) = "__proto__")
                     or else (Kind (P.A) = String_Literal
                             and then Source_Text (P.A) in """__proto__""" | "'__proto__'"));
               begin
                  if P.Flag then
                     Expression (P.A, S);
                  end if;
                  if P.Var = Shorthand and then P.B = 0 then
                     Emit_Load_Name (P.A, S);
                  elsif not P.Flag then
                     Named_Expression (P.B, S, Key_Atom (P.A));
                  else
                     Expression (P.B, S);
                  end if;
                  if Is_Proto then
                     Emit (Set_Proto_Of, N => E);
                  elsif P.Flag then
                     Emit (Define_Keyed, N => E);
                  else
                     Emit (Define_Named, Key_Atom (P.A), 0, New_Cache, E);
                  end if;
               end;
            end if;
         end;
         E := Nd (E).Next;
      end loop;
   end Object_Literal;

   procedure Array_Literal (N : Node_Id; S : Natural) is
      E      : Node_Id := Nd (N).A;
      Simple : Boolean := True;
      Count  : Natural := 0;
   begin
      while E /= 0 loop
         if Kind (E) in Spread_Element | Hole then
            Simple := False;
         end if;
         E := Nd (E).Next;
      end loop;
      E := Nd (N).A;
      if Simple then
         while E /= 0 loop
            Expression (E, S);
            Count := Count + 1;
            E := Nd (E).Next;
         end loop;
         Emit (New_Array, Count, N => N);
      else
         Emit (New_Array, 0, N => N);
         while E /= 0 loop
            case Kind (E) is
               when Hole =>
                  Emit (Array_Hole);
               when Spread_Element =>
                  Expression (Nd (E).A, S);
                  Emit (Array_Spread, N => E);
               when others =>
                  Expression (E, S);
                  Emit (Array_Append);
            end case;
            E := Nd (E).Next;
         end loop;
      end if;
   end Array_Literal;

   procedure Expression (N : Node_Id; S : Natural) is
      X : constant Node := Nd (N);
   begin
      if Failed then
         return;
      end if;
      case X.Kind is
         when Identifier =>
            Emit_Load_Name (N, S);
         when Number_Literal =>
            declare
               Bits   : Interpres.Numbers.Double_Bits;
               Legacy : Boolean;
               R      : Interpres.Numbers.Number_Status;
               use type Interpres.Numbers.Number_Status;
            begin
               if Src (X.Last) = Character'Pos ('n') then
                  --  A BigInt: its digits, as written (0x, 0o, 0b, separators).
                  declare
                     T  : String (1 .. X.Last - X.First);
                     SI : String_Id;
                     A  : Atom;
                  begin
                     for K in T'Range loop
                        T (K) := Character'Val (Src (X.First + K - 1));
                     end loop;
                     Make_String (Hp.all, T, SI);
                     Intern (Hp.all, SI, A);
                     Emit (Push_BigInt, Integer (A), N => N);
                  end;
                  return;
               end if;
               Interpres.Numbers.Numeric_Value (Src.all, X.First, X.Last, Bits, Legacy, R);
               if R /= Interpres.Numbers.Ok then
                  Fail (Unsupported, N, "this numeric literal is not supported");
                  return;
               end if;
               Emit_Number (Bits, N);
            end;
         when String_Literal =>
            String_Literal_Value (N);
         when Boolean_Literal =>
            Emit ((if X.Var = Is_True then Push_True else Push_False), N => N);
         when Null_Literal =>
            Emit (Push_Null, N => N);
         when This_Expression =>
            Emit (Load_This, N => N);
         when Regexp_Literal =>
            --  /body/flags: the body as UTF-16, the flags after the last slash.
            declare
               F     : constant Positive := Nd (N).First;
               L     : constant Natural := Nd (N).Last;
               Slash : Natural := L;
               U     : Unit_Array (1 .. 2 * (L - F + 1));
               Count : Natural := 0;
               K     : Positive;
               C     : Interpres.UTF8.Scalar;
               W     : Natural;
               S1, S2 : String_Id;
               A1, A2 : Atom;
            begin
               while Slash > F and then Src (Slash) /= Character'Pos ('/') loop
                  Slash := Slash - 1;
               end loop;
               K := F + 1;
               while K < Slash loop
                  Interpres.UTF8.Decode (Src.all, K, C, W);
                  if W = 0 then
                     W := 1;
                     C := 16#FFFD#;
                  end if;
                  if C >= 16#10000# then
                     U (Count + 1) := Code_Unit (16#D800# + (C - 16#10000#) / 1024);
                     U (Count + 2) := Code_Unit (16#DC00# + (C - 16#10000#) mod 1024);
                     Count := Count + 2;
                  else
                     Count := Count + 1;
                     U (Count) := Code_Unit (C);
                  end if;
                  K := K + W;
               end loop;
               Make_String (Hp.all, U (1 .. Count), S1);
               Intern (Hp.all, S1, A1);
               declare
                  FU : Unit_Array (1 .. L - Slash);
               begin
                  for J in FU'Range loop
                     FU (J) := Code_Unit (Src (Slash + J));
                  end loop;
                  Make_String (Hp.all, FU, S2);
                  Intern (Hp.all, S2, A2);
               end;
               Emit (Make_Regexp, Integer (A1), Integer (A2), N => N);
            end;
         when Template_Literal =>
            declare
               P     : Node_Id := X.A;
               First : Boolean := True;
            begin
               while P /= 0 loop
                  Template_Part_Value (P);
                  if not First then
                     Emit (Add);
                  end if;
                  First := False;
                  if Nd (P).A /= 0 then
                     Expression (Nd (P).A, S);
                     Emit (To_String, N => Nd (P).A);
                     Emit (Add);
                  end if;
                  P := Nd (P).Next;
               end loop;
            end;
         when Array_Expression =>
            Array_Literal (N, S);
         when Object_Expression =>
            Object_Literal (N, S);
         when Function_Expression | Arrow_Function =>
            Function_Value (N, S);
         when Unary_Expression =>
            if X.Var = Init then            --  delete
               declare
                  T      : constant Node_Id := X.A;
                  Strict : constant Integer := (if Scopes (S).Strict then 1 else 0);
               begin
                  if Kind (T) = Member_Expression then
                     Expression (Nd (T).A, S);
                     if Nd (T).Var = Computed then
                        Expression (Nd (T).B, S);
                        Emit (Delete_Keyed, 0, Strict, N => N);
                     else
                        Emit (Delete_Named, Key_Atom (Nd (T).B), Strict, N => N);
                     end if;
                  elsif Kind (T) = Identifier then
                     Emit (Push_False);   --  a binding is never deleted
                  else
                     Expression (T, S);
                     Emit (Pop);
                     Emit (Push_True);
                  end if;
               end;
            elsif X.Var = Get then          --  typeof
               if Kind (X.A) = Identifier and then Lookup (S, Name_Of (X.A)) = 0
                 and then Source_Text (X.A) /= "undefined"
               then
                  Emit (Typeof_Global, Name_Of (X.A), 0, New_Cache, N);
               else
                  Expression (X.A, S);
               end if;
               Emit (Op_Typeof, N => N);
            elsif X.Var = Set then          --  void
               Expression (X.A, S);
               Emit (Pop);
               Emit (Push_Undefined);
            else
               Expression (X.A, S);
               Emit ((case X.Op is
                        when Minus => Neg,
                        when Plus => Plus,
                        when Bang => Op_Not,
                        when others => Bit_Not), N => N);
            end if;
         when Update_Expression =>
            Update (N, S);
         when Binary_Expression =>
            Expression (X.A, S);
            Expression (X.B, S);
            if X.Op = None then
               --  in and instanceof are words: the parser leaves Op None
               --  and the text between says which.
               declare
                  Mid : constant Natural := Nd (X.A).Last + 1;
                  I   : Natural := Mid;
               begin
                  --  Past spaces, comments and the left side's parentheses.
                  while I < Nd (X.B).First and then Src (I) /= Character'Pos ('i') loop
                     if Src (I) = Character'Pos ('/') and then Src (I + 1) = Character'Pos ('*') then
                        I := I + 2;
                        while Src (I) /= Character'Pos ('*') or else Src (I + 1) /= Character'Pos ('/') loop
                           I := I + 1;
                        end loop;
                        I := I + 1;
                     elsif Src (I) = Character'Pos ('/') then
                        while Src (I) not in 10 | 13 loop
                           I := I + 1;
                        end loop;
                     end if;
                     I := I + 1;
                  end loop;
                  if I + 1 <= Src'Last and then Src (I) = Character'Pos ('i') and then Src (I + 1) = Character'Pos ('n')
                    and then (I + 2 > Src'Last or else Src (I + 2) /= Character'Pos ('s'))
                  then
                     Emit (Op_In, N => N);
                  else
                     Emit (Op_Instanceof, N => N);
                  end if;
               end;
            else
               Emit (Binary_Op (X.Op), N => N);
            end if;
         when Logical_Expression =>
            Expression (X.A, S);
            declare
               J : Natural;
            begin
               Emit ((case X.Op is
                        when And_And => Jump_If_False_Keep,
                        when Or_Or => Jump_If_True_Keep,
                        when others => Jump_If_Not_Nullish_Keep), N => N);
               J := Pg.Code_Count;
               Expression (X.B, S);
               Patch (J, Here);
            end;
         when Conditional_Expression =>
            declare
               J1, J2 : Natural;
            begin
               Expression (X.A, S);
               Emit (Jump_If_False);
               J1 := Pg.Code_Count;
               Expression (X.B, S);
               Emit (Jump);
               J2 := Pg.Code_Count;
               Patch (J1, Here);
               Expression (X.C, S);
               Patch (J2, Here);
            end;
         when Assignment_Expression =>
            Assignment (N, S);
         when Sequence_Expression =>
            declare
               E : Node_Id := X.A;
            begin
               while E /= 0 loop
                  Expression (E, S);
                  if Nd (E).Next /= 0 then
                     Emit (Pop);
                  end if;
                  E := Nd (E).Next;
               end loop;
            end;
         when Member_Expression | Call_Expression =>
            Chain (N, S);
         when New_Expression =>
            declare
               Argc : Integer;
            begin
               Expression (X.A, S);
               Arguments (X.B, S, Argc);
               if Argc < 0 then
                  Emit (Construct_Spread, N => N);
               else
                  Emit (Construct, Argc, N => N);
               end if;
            end;
         when Class_Expression =>
            Class_Value (N, S);
         when Await_Expression =>
            Expression (X.A, S);
            Emit (Await_Op, N => N);
         when Import_Call =>
            Expression (X.A, S);
            if X.B /= 0 then
               Expression (X.B, S);   --  evaluated for its effects; the options are not read
               Emit (Pop);
            end if;
            Emit (Dynamic_Import, N => N);
         when Yield_Expression =>
            if X.Flag then
               --  yield* : each of the inner iterator's values, yielded.
               declare
                  Top, Exit_J : Natural;
               begin
                  Expression (X.A, S);
                  Emit (Iter_Start, N => N);
                  Top := Label_Here;
                  Emit (Iter_Next, N => N);
                  Exit_J := Pg.Code_Count;
                  Emit (Yield_Op, N => N);
                  Emit (Pop);
                  Emit (Jump, Top);
                  Patch (Exit_J, Here);
                  Emit (Push_Undefined);
               end;
            else
               if X.A /= 0 then
                  Expression (X.A, S);
               else
                  Emit (Push_Undefined);
               end if;
               Emit (Yield_Op, N => N);
            end if;
         when Private_Identifier =>
            Emit (Push_String, Private_Atom (N), N => N);   --  #x in o
         when Spread_Element =>
            Fail (Unsupported, N, "a spread here is not supported");
         when others =>
            Fail (Unsupported, N, "this expression is not supported yet: " & Node_Kind'Image (X.Kind));
      end case;
   end Expression;

   ------------------------------------------------------------------------
   --  Patterns
   ------------------------------------------------------------------------

   --  Bind the value on top (popped) to the pattern P: Init for a
   --  declaration, else an assignment.
   procedure Bind_Pattern (P : Node_Id; S : Natural; Init : Boolean) is
   begin
      case Kind (P) is
         when Identifier =>
            Emit_Store_Name (P, S, Init);
            Emit (Pop);
         when Member_Expression =>
            --  [v]: the base goes under the value.
            Target_Base (P, S);
            if Nd (P).Var = Computed then
               Emit (Rot3);   --  [o k v]
            else
               Emit (Swap);   --  [o v]
            end if;
            Target_Store (P, S);
            Emit (Pop);
         when Assignment_Expression =>
            --  A default: used when the value is undefined.
            declare
               J : Natural;
            begin
               Emit (Jump_If_Not_Empty, N => P);
               J := Pg.Code_Count;
               if Kind (Nd (P).A) = Identifier then
                  Named_Expression (Nd (P).B, S, Name_Of (Nd (P).A));
               else
                  Expression (Nd (P).B, S);
               end if;
               Patch (J, Here);
               Bind_Pattern (Nd (P).A, S, Init);
            end;
         when Object_Expression =>
            declare
               E : Node_Id := Nd (P).A;
            begin
               Emit (Check_Object, 1, N => P);
               while E /= 0 loop
                  if Kind (E) = Spread_Element then
                     --  The rest: a copy without the keys named before it.
                     declare
                        F     : Node_Id := Nd (P).A;
                        Count : Natural := 0;
                     begin
                        Emit (Dup);
                        while F /= E loop
                           if Nd (F).Flag then
                              Fail (Unsupported, F, "a computed key before a rest property is not supported yet");
                              return;
                           end if;
                           Emit (Push_String, Key_Atom (Nd (F).A));
                           Count := Count + 1;
                           F := Nd (F).Next;
                        end loop;
                        Emit (Object_Rest, Count, N => E);
                        Bind_Pattern (Nd (E).A, S, Init);
                     end;
                     exit;
                  end if;
                  Emit (Dup);
                  if Nd (E).Flag then
                     Expression (Nd (E).A, S);
                     Emit (Get_Keyed, N => E);
                  else
                     Emit (Get_Named, Key_Atom (Nd (E).A), 0, New_Cache, E);
                  end if;
                  if Nd (E).Var = Shorthand and then Nd (E).B = 0 then
                     Bind_Pattern (Nd (E).A, S, Init);
                  else
                     Bind_Pattern (Nd (E).B, S, Init);
                  end if;
                  E := Nd (E).Next;
               end loop;
               Emit (Pop);
            end;
         when Array_Expression =>
            declare
               E : Node_Id := Nd (P).A;
            begin
               Emit (Iter_Start, N => P);
               while E /= 0 loop
                  case Kind (E) is
                     when Hole =>
                        Emit (Iter_Value);
                        Emit (Pop);
                     when Spread_Element =>
                        Emit (Iter_Rest);
                        Bind_Pattern (Nd (E).A, S, Init);
                     when others =>
                        Emit (Iter_Value);
                        Bind_Pattern (E, S, Init);
                  end case;
                  E := Nd (E).Next;
               end loop;
               Emit (Iter_Close);
            end;
         when others =>
            Fail (Unsupported, P, "this pattern is not supported");
      end case;
   end Bind_Pattern;

   ------------------------------------------------------------------------
   --  Functions
   ------------------------------------------------------------------------

   --  Functions to compile after the current one: their nodes and scopes.
   Max_Queue : constant := Max_Functions;
   type Queue_Entry is record
      N      : Node_Id := 0;
      Info   : Natural := 0;
      Fields : Boolean := False;   --  N is a class: its field initialiser
      Static : Boolean := False;   --  ... the static one
   end record;
   type Queue_Array is array (1 .. Max_Queue) of Queue_Entry;
   Queue      : Queue_Array;
   Queue_Head : Natural := 0;
   Queue_Tail : Natural := 0;

   --  A closure of the function N: its Function_Info is made now, its code later.
   procedure Named_Expression (N : Node_Id; S : Natural; Name : Atom) is
   begin
      if Kind (N) in Function_Expression | Arrow_Function and then Nd (N).A = 0 and then not Nd (N).Parens then
         Function_Value (N, S, Name);
      elsif Kind (N) = Class_Expression and then Nd (N).A = 0 and then not Nd (N).Parens then
         Class_Value (N, S, Name);
      else
         Expression (N, S);
      end if;
   end Named_Expression;

   procedure Function_Value (N : Node_Id; S : Natural; Name : Atom := 0; Closure : Boolean := True) is
      pragma Unreferenced (S);
   begin
      if Failed then
         return;
      end if;
      if Pg.Func_Count = Max_Functions or else Queue_Tail = Max_Queue then
         Fail (Too_Large, N, "too many functions");
         return;
      end if;
      Pg.Func_Count := Pg.Func_Count + 1;
      Queue_Tail := Queue_Tail + 1;
      Queue (Queue_Tail) := (N => N, Info => Pg.Func_Count, others => <>);
      Scopes (Scope_Of (N)).Info := Pg.Func_Count;
      Pg.Funcs (Pg.Func_Count) := (Name => (if Nd (N).A /= 0 then Name_Of (Nd (N).A) else Name), others => <>);
      Pg.Funcs (Pg.Func_Count).Is_Async := Nd (N).Async;
      Pg.Funcs (Pg.Func_Count).Is_Generator := Nd (N).Flag and then Kind (N) /= Arrow_Function;
      if Closure then
         Emit (Make_Closure, Pg.Func_Count, N => N);
      end if;
   end Function_Value;

   --  At a scope's start: a context when it needs one, the TDZ of its
   --  let, const and class, and its function declarations made.
   procedure Enter_Scope (B : Natural; First : Node_Id; Functions : Boolean) is
      K : Natural := Scopes (B).First_Name;
   begin
      if Scopes (B).Kind = Block_Scope and then Scopes (B).Has_Context then
         Emit (Push_Context, Scopes (B).Ctx_Count);
      end if;
      while K /= 0 loop
         if Names (K).Kind in N_Let | N_Const | N_Class then
            Emit (Push_Empty);
            if Names (K).Captured then
               Emit (Store_Ctx, 0, Names (K).Slot);
            else
               Emit (Store_Local, Names (K).Reg);
            end if;
            Emit (Pop);
         end if;
         K := Names (K).Next;
      end loop;
      if Functions then
         declare
            E : Node_Id := First;
         begin
            while E /= 0 loop
               declare
                  F : constant Node_Id :=
                    (if Kind (E) = Function_Declaration then E
                     elsif Kind (E) in Export_Named | Export_Default and then Nd (E).A /= 0
                       and then Kind (Nd (E).A) = Function_Declaration then Nd (E).A
                     else 0);
                  Fa : constant Atom := (if F = 0 then 0 elsif Nd (F).A /= 0 then Name_Of (Nd (F).A)
                                         else Default_Atom);
               begin
                  if F /= 0 then
                     Function_Value (F, B, (if Nd (F).A = 0 then Atom_Of ("default") else 0));
                     if Scopes (B).Kind = Script_Scope then
                        Emit (Declare_Global, Fa, 0);
                     end if;
                     Emit_Store_Atom (Fa, B, F, True);
                     Emit (Pop);
                  end if;
               end;
               E := Nd (E).Next;
            end loop;
         end;
      end if;
   end Enter_Scope;

   procedure Leave_Scope (B : Natural) is
   begin
      if Scopes (B).Kind = Block_Scope and then Scopes (B).Has_Context then
         Emit (Pop_Context);
      end if;
   end Leave_Scope;

   --  The way out of the constructs inside target index T: close what
   --  they opened (contexts, handlers, iterators, finally blocks).
   procedure Unwind_To (T : Natural; S : Natural; Keep_Top : Boolean := False) is
   begin
      for K in reverse T + 1 .. Target_Top loop
         case Targets (K).Kind is
            when Context_Target =>
               Emit (Pop_Context);
            when Try_Target =>
               Emit (Try_End);
            when Iterator_Target | Switch_Target =>
               if Keep_Top then
                  Emit (Swap);   --  a return's value stays on top
               end if;
               Emit ((if Targets (K).Kind = Iterator_Target then Iter_Close else Pop));
            when Finally_Target =>
               declare
                  Saved_Top : constant Natural := Target_Top;
               begin
                  --  The finally block runs with the targets outside it.
                  Target_Top := K - 1;
                  Statement (Targets (K).Finally_N, S);
                  Target_Top := Saved_Top;
               end;
            when Loop_Target | Label_Target =>
               null;
         end case;
      end loop;
   end Unwind_To;

   procedure Emit_Break (N : Node_Id; S : Natural; Is_Continue : Boolean) is
      Label : constant Atom := (if Nd (N).A /= 0 then Name_Of (Nd (N).A) else 0);
   begin
      for K in reverse 1 .. Target_Top loop
         declare
            T  : Jump_Target renames Targets (K);
            Ok : constant Boolean :=
              (if Is_Continue then T.Kind = Loop_Target and then (Label = 0 or else T.Label = Label)
               elsif Label = 0 then T.Kind in Loop_Target | Switch_Target
               else T.Kind in Loop_Target | Switch_Target | Label_Target and then T.Label = Label);
         begin
            if Ok then
               Unwind_To (K, S);
               --  A switch's break leaves its discriminant for the end to pop: Unwind_To
               --  popped it when crossing; a break out of this very switch does not.
               Emit (Jump, 0, (if Is_Continue then T.Continues else T.Breaks), N => N);
               if Is_Continue then
                  T.Continues := Pg.Code_Count;
               else
                  T.Breaks := Pg.Code_Count;
               end if;
               return;
            end if;
         end;
      end loop;
      Fail (Early_Error, N, "a break or continue with no target");
   end Emit_Break;

   --  A loop's body, with its break and continue target pushed.
   procedure Loop_Body (Body_N : Node_Id; S : Natural; Label : Atom; T_Index : out Natural) is
   begin
      Push_Target ((Kind => Loop_Target, Label => Label, others => <>));
      T_Index := Target_Top;
      Statement (Body_N, S);
   end Loop_Body;

   procedure Declaration (N : Node_Id; S : Natural) is
      D : Node_Id := Nd (N).A;
   begin
      while D /= 0 loop
         if Nd (D).B /= 0 then
            if Kind (Nd (D).A) = Identifier then
               Named_Expression (Nd (D).B, S, Name_Of (Nd (D).A));
            else
               Expression (Nd (D).B, S);
            end if;
            if Kind (Nd (D).A) = Identifier and then Lookup (S, Name_Of (Nd (D).A)) = 0
              and then Nd (N).Var = Var
            then
               Emit (Declare_Global, Name_Of (Nd (D).A), 0);
            end if;
            Bind_Pattern (Nd (D).A, S, True);
         elsif Nd (N).Var /= Var then
            Emit (Push_Undefined);
            Bind_Pattern (Nd (D).A, S, True);
         elsif Kind (Nd (D).A) = Identifier and then Lookup (S, Name_Of (Nd (D).A)) = 0 then
            Emit (Declare_Global, Name_Of (Nd (D).A), 0);
         end if;
         D := Nd (D).Next;
      end loop;
   end Declaration;

   procedure For_Each (N : Node_Id; S : Natural; Label : Atom) is
      X      : constant Node := Nd (N);
      H      : constant Natural := Scope_Of (N);
      Top    : Natural;
      Exit_J : Natural;
      TI     : Natural;
      Decl   : constant Boolean := Kind (X.A) = Var_Declaration;
      Lexical : constant Boolean := Decl and then Nd (X.A).Var in Let | Const;
      Fresh  : constant Boolean := Lexical and then Scopes (H).Has_Context;
   begin
      if Lexical then
         --  It is evaluated where the loop's names are, and not ready.
         Enter_Scope (H, 0, False);
         Expression (X.B, H);
         Leave_Scope (H);
      else
         Expression (X.B, S);
      end if;
      Emit ((if X.Kind = For_In_Statement then For_In_Start else Iter_Start), N => N);
      Push_Target ((Kind => Iterator_Target, others => <>));
      Top := Label_Here;
      Emit ((if X.Kind = For_In_Statement then For_In_Next else Iter_Next), N => N);
      Exit_J := Pg.Code_Count;
      if X.Async then
         Emit (Await_Op, N => N);   --  for await: each value awaited
      end if;
      if Fresh then
         Emit (Push_Context, Scopes (H).Ctx_Count);
         Push_Target ((Kind => Context_Target, others => <>));
      end if;
      if Decl then
         declare
            D : constant Node_Id := Nd (X.A).A;
         begin
            if not Lexical and then Kind (Nd (D).A) = Identifier and then Lookup (H, Name_Of (Nd (D).A)) = 0 then
               Emit (Declare_Global, Name_Of (Nd (D).A), 0);
            end if;
            Bind_Pattern (Nd (D).A, H, True);
         end;
      else
         Bind_Pattern (X.A, H, False);
      end if;
      Loop_Body (X.D, H, Label, TI);
      Patch_Chain (Targets (TI).Continues, Here);
      Target_Top := Target_Top - 1;            --  the loop target
      if Fresh then
         Emit (Pop_Context);
         Target_Top := Target_Top - 1;
      end if;
      Emit (Jump, Top);
      Patch (Exit_J, Here);
      declare
         Breaks : constant Natural := Targets (TI).Breaks;
      begin
         Target_Top := Target_Top - 1;         --  the iterator
         if Breaks /= 0 then
            --  A break left the iterator on the stack (it crossed no
            --  Iterator_Target of its own): pop it here.
            declare
               Skip : Natural;
            begin
               Emit (Jump);
               Skip := Pg.Code_Count;
               Patch_Chain (Breaks, Here);
               if Fresh then
                  Emit (Pop_Context);
               end if;
               Emit (Iter_Close);
               Patch (Skip, Here);
            end;
         end if;
      end;
   end For_Each;

   procedure Statement (N : Node_Id; S : Natural) is
      X     : constant Node := Nd (N);
      Label : constant Atom := Pending_Label;
   begin
      if Failed or else N = 0 then
         return;
      end if;
      Pending_Label := 0;
      case X.Kind is
         when Expression_Statement =>
            if Kind (X.A) = Update_Expression then
               Update (X.A, S, Discard => True);
            else
               Expression (X.A, S);
            end if;
            Emit (Pop);
         when Var_Declaration =>
            Declaration (N, S);
         when Function_Declaration =>
            null;   --  made at its scope's start
         when Empty_Statement | Debugger_Statement =>
            null;
         when Return_Statement =>
            if X.A /= 0 then
               Expression (X.A, S);
            else
               Emit (Push_Undefined);
            end if;
            --  Leave every construct of this function (finally blocks run).
            Unwind_To (0, S, Keep_Top => True);
            Emit (Return_Op, N => N);
         when If_Statement =>
            declare
               J1, J2 : Natural;
            begin
               Expression (X.A, S);
               Emit (Jump_If_False);
               J1 := Pg.Code_Count;
               Statement (X.B, S);
               if X.C /= 0 then
                  Emit (Jump);
                  J2 := Pg.Code_Count;
                  Patch (J1, Here);
                  Statement (X.C, S);
                  Patch (J2, Here);
               else
                  Patch (J1, Here);
               end if;
            end;
         when Block =>
            declare
               B : constant Natural := Scope_Of (N);
            begin
               Enter_Scope (B, X.A, True);
               if Scopes (B).Has_Context then
                  Push_Target ((Kind => Context_Target, others => <>));
               end if;
               Statements (X.A, B);
               if Scopes (B).Has_Context then
                  Target_Top := Target_Top - 1;
               end if;
               Leave_Scope (B);
            end;
         when While_Statement =>
            declare
               Top, J, TI : Natural;
            begin
               Top := Label_Here;
               Expression (X.A, S);
               Emit (Jump_If_False);
               J := Pg.Code_Count;
               Loop_Body (X.D, S, Label, TI);
               Patch_Chain (Targets (TI).Continues, Top);
               Emit (Jump, Top);
               Patch (J, Here);
               Patch_Chain (Targets (TI).Breaks, Here);
               Target_Top := Target_Top - 1;
            end;
         when Do_While_Statement =>
            declare
               Top, TI : Natural;
            begin
               Top := Label_Here;
               Loop_Body (X.D, S, Label, TI);
               Patch_Chain (Targets (TI).Continues, Here);
               Expression (X.A, S);
               Emit (Jump_If_True, Top);
               Patch_Chain (Targets (TI).Breaks, Here);
               Target_Top := Target_Top - 1;
            end;
         when For_Statement =>
            declare
               H        : constant Natural := Scope_Of (N);
               Top, J, TI : Natural;
               Has_Ctx  : constant Boolean := Scopes (H).Has_Context;
            begin
               Enter_Scope (H, 0, False);
               if Has_Ctx then
                  Push_Target ((Kind => Context_Target, others => <>));
               end if;
               if X.A /= 0 then
                  if Kind (X.A) = Var_Declaration then
                     Declaration (X.A, H);
                  else
                     Expression (X.A, H);
                     Emit (Pop);
                  end if;
               end if;
               Top := Label_Here;
               J := 0;
               if X.B /= 0 then
                  Expression (X.B, H);
                  Emit (Jump_If_False);
                  J := Pg.Code_Count;
               end if;
               Loop_Body (X.D, H, Label, TI);
               Patch_Chain (Targets (TI).Continues, Here);
               if Has_Ctx then
                  Emit (Copy_Context);   --  each iteration its own let bindings
               end if;
               if X.C /= 0 then
                  if Kind (X.C) = Update_Expression then
                     Update (X.C, H, Discard => True);
                  else
                     Expression (X.C, H);
                  end if;
                  Emit (Pop);
               end if;
               Emit (Jump, Top);
               if J /= 0 then
                  Patch (J, Here);
               end if;
               Patch_Chain (Targets (TI).Breaks, Here);
               Target_Top := Target_Top - 1;
               if Has_Ctx then
                  Target_Top := Target_Top - 1;
               end if;
               Leave_Scope (H);
            end;
         when For_In_Statement | For_Of_Statement =>
            For_Each (N, S, Label);
         when Break_Statement =>
            Emit_Break (N, S, False);
         when Continue_Statement =>
            Emit_Break (N, S, True);
         when Labeled_Statement =>
            if Kind (X.B) in For_Statement | For_In_Statement | For_Of_Statement | While_Statement
              | Do_While_Statement
            then
               Pending_Label := Name_Of (X.A);
               Statement (X.B, S);
            else
               Push_Target ((Kind => Label_Target, Label => Name_Of (X.A), others => <>));
               declare
                  TI : constant Natural := Target_Top;
               begin
                  Statement (X.B, S);
                  Patch_Chain (Targets (TI).Breaks, Here);
                  Target_Top := Target_Top - 1;
               end;
            end if;
         when Throw_Statement =>
            Expression (X.A, S);
            Emit (Throw, N => N);
         when Try_Statement =>
            declare
               Catch_At, Fin_Throw, Done1, Done2 : Natural := 0;
               Has_Finally : constant Boolean := X.D /= 0;
            begin
               if Has_Finally then
                  Push_Target ((Kind => Finally_Target, Finally_N => X.D, others => <>));
               end if;
               Emit (Try_Begin, N => N);
               Catch_At := Pg.Code_Count;
               Push_Target ((Kind => Try_Target, others => <>));
               Statement (X.A, S);
               Target_Top := Target_Top - 1;
               Emit (Try_End);
               if Has_Finally then
                  Target_Top := Target_Top - 1;
                  Statement (X.D, S);
                  Push_Target ((Kind => Finally_Target, Finally_N => X.D, others => <>));
               end if;
               Emit (Jump);
               Done1 := Pg.Code_Count;
               --  The catch clause.
               Patch (Catch_At, Here);
               if X.C /= 0 then
                  declare
                     C : constant Natural := Catch_Scope (N);
                  begin
                     if Has_Finally then
                        Emit (Try_Begin);
                        Fin_Throw := Pg.Code_Count;
                        Push_Target ((Kind => Try_Target, others => <>));
                     end if;
                     Enter_Scope (C, 0, False);
                     if Scopes (C).Has_Context then
                        Push_Target ((Kind => Context_Target, others => <>));
                     end if;
                     Emit (Push_Exception);
                     if X.B /= 0 then
                        Bind_Pattern (X.B, C, True);
                     else
                        Emit (Pop);
                     end if;
                     Statement (X.C, C);
                     if Scopes (C).Has_Context then
                        Target_Top := Target_Top - 1;
                     end if;
                     Leave_Scope (C);
                     if Has_Finally then
                        Target_Top := Target_Top - 1;
                        Emit (Try_End);
                        Target_Top := Target_Top - 1;
                        Statement (X.D, S);
                        Emit (Jump);
                        Done2 := Pg.Code_Count;
                        --  An exception in the catch: run finally, then rethrow.
                        Patch (Fin_Throw, Here);
                        Emit (Push_Exception);
                        Statement (X.D, S);
                        Emit (Throw);
                     end if;
                  end;
               else
                  --  try .. finally: the exception runs finally and goes on.
                  Target_Top := Target_Top - 1;
                  Emit (Push_Exception);
                  Statement (X.D, S);
                  Emit (Throw);
               end if;
               Patch (Done1, Here);
               if Done2 /= 0 then
                  Patch (Done2, Here);
               end if;
            end;
         when Switch_Statement =>
            declare
               B       : constant Natural := Scope_Of (N);
               C       : Node_Id := X.B;
               Count   : Natural := 0;
               Dflt    : Natural := 0;
               TI      : Natural;
            begin
               Expression (X.A, S);
               Enter_Scope (B, 0, False);
               --  The cases' function declarations.
               declare
                  E : Node_Id := X.B;
               begin
                  while E /= 0 loop
                     Enter_Scope_Functions : declare
                        F : Node_Id := Nd (E).B;
                     begin
                        while F /= 0 loop
                           if Kind (F) = Function_Declaration then
                              Function_Value (F, B);
                              Emit_Store_Atom (Name_Of (Nd (F).A), B, F, True);
                              Emit (Pop);
                           end if;
                           F := Nd (F).Next;
                        end loop;
                     end Enter_Scope_Functions;
                     E := Nd (E).Next;
                  end loop;
               end;
               while C /= 0 loop
                  Count := Count + 1;
                  C := Nd (C).Next;
               end loop;
               declare
                  Jumps : array (1 .. Count) of Natural := [others => 0];
                  K     : Natural := 0;
                  Miss  : Natural;
               begin
                  C := X.B;
                  while C /= 0 loop
                     K := K + 1;
                     if Nd (C).A /= 0 then
                        Emit (Dup);
                        Expression (Nd (C).A, B);
                        Emit (Strict_Eq);
                        Emit (Jump_If_True);
                        Jumps (K) := Pg.Code_Count;
                     else
                        Dflt := K;
                     end if;
                     C := Nd (C).Next;
                  end loop;
                  Emit (Jump);
                  Miss := Pg.Code_Count;
                  Push_Target ((Kind => Switch_Target, Label => Label, others => <>));
                  TI := Target_Top;
                  if Scopes (B).Has_Context then
                     Push_Target ((Kind => Context_Target, others => <>));
                  end if;
                  C := X.B;
                  K := 0;
                  while C /= 0 loop
                     K := K + 1;
                     if Jumps (K) /= 0 then
                        Patch (Jumps (K), Here);
                     end if;
                     if K = Dflt then
                        Patch (Miss, Here);
                     end if;
                     Statements (Nd (C).B, B);
                     C := Nd (C).Next;
                  end loop;
                  if Dflt = 0 then
                     Patch (Miss, Here);
                  end if;
                  if Scopes (B).Has_Context then
                     Target_Top := Target_Top - 1;
                  end if;
                  --  A break from the switch: it leaves the context and the
                  --  discriminant as they were at the end.
                  declare
                     Breaks : constant Natural := Targets (TI).Breaks;
                  begin
                     Target_Top := TI - 1;
                     if Breaks /= 0 then
                        Patch_Chain (Breaks, Here);
                     end if;
                  end;
                  Leave_Scope (B);
                  Emit (Pop);
               end;
            end;
         when Class_Declaration =>
            Class_Value (N, S);
            Emit_Store_Atom (Name_Of (X.A), S, N, True);
            Emit (Pop);
         when Import_Declaration | Export_All =>
            null;
         when Export_Named =>
            if X.A /= 0 then
               Statement (X.A, S);
            end if;
         when Export_Default =>
            if Kind (X.A) = Function_Declaration then
               null;   --  hoisted
            elsif Kind (X.A) = Class_Declaration and then Nd (X.A).A /= 0 then
               Statement (X.A, S);
            else
               if Kind (X.A) = Class_Declaration then
                  Class_Value (X.A, S, Atom_Of ("default"));
               else
                  Named_Expression (X.A, S, Atom_Of ("default"));
               end if;
               Emit_Store_Atom (Default_Atom, S, N, True);
               Emit (Pop);
            end if;
         when others =>
            Fail (Unsupported, N, "this statement is not supported yet: " & Node_Kind'Image (X.Kind));
      end case;
   end Statement;

   procedure Statements (First : Node_Id; S : Natural) is
      E : Node_Id := First;
   begin
      while E /= 0 and then not Failed loop
         Statement (E, S);
         E := Nd (E).Next;
      end loop;
   end Statements;

   function Has_Members (C : Node_Id; Static : Boolean) return Boolean is
      M : Node_Id := Nd (C).C;
   begin
      while M /= 0 loop
         if (Static and then Kind (M) = Static_Block)
           or else (Nd (M).Static = Static
                    and then (Kind (M) = Field_Definition
                              or else (not Static and then Kind (M) = Method_Definition
                                       and then Is_Private (Nd (M).A))))
         then
            return True;
         end if;
         M := Nd (M).Next;
      end loop;
      return False;
   end Has_Members;

   function Field_Function (C : Node_Id; Static : Boolean) return Natural is
   begin
      if Pg.Func_Count = Max_Functions or else Queue_Tail = Max_Queue then
         Fail (Too_Large, C, "too many functions");
         return 0;
      end if;
      Pg.Func_Count := Pg.Func_Count + 1;
      Pg.Funcs (Pg.Func_Count) := (others => <>);
      Queue_Tail := Queue_Tail + 1;
      Queue (Queue_Tail) := (N => C, Info => Pg.Func_Count, Fields => True, Static => Static);
      return Pg.Func_Count;
   end Field_Function;

   --  A class's methods (their closures, on the object under them).
   procedure Define_Method (M : Node_Id; CS : Natural; Under : Natural) is
      Key  : constant Node_Id := Nd (M).A;
      Comp : constant Boolean := Nd (M).Flag;
      Ka   : constant Atom := (if Comp then 0 else Key_Atom (Key));
   begin
      if Comp then
         Expression (Key, CS);
         Emit (To_Property_Key);
      end if;
      Function_Value (Nd (M).B, CS, (if Comp or else Nd (M).Var not in Get | Set then Ka
                                     else Accessor_Name (Nd (M).Var = Get, Ka)));
      Pg.Funcs (Pg.Func_Count).Is_Method := True;
      Emit (Set_Home, 0, 0, Under + (if Comp then 1 else 0));
      case Nd (M).Var is
         when Get => Emit (Define_Getter, Ka, 1, N => M);
         when Set => Emit (Define_Setter, Ka, 1, N => M);
         when others =>
            if Comp then
               Emit (Define_Keyed, 0, 1, N => M);
            else
               Emit (Define_Named, Ka, 1, N => M);
            end if;
      end case;
   end Define_Method;

   procedure Class_Value (N : Node_Id; S : Natural; Given : Atom := 0) is
      X     : constant Node := Nd (N);
      CS    : constant Natural := Scope_Of (N);
      M     : Node_Id := X.C;
      Ctor  : Node_Id := 0;
      Info  : Natural;
      Name  : constant Atom := (if X.A /= 0 then Name_Of (X.A) else Given);
      pragma Unreferenced (S);
   begin
      Enter_Scope (CS, 0, False);
      if X.B /= 0 then
         Expression (X.B, CS);
      end if;
      while M /= 0 loop
         if Kind (M) = Method_Definition and then Nd (M).Var = Init then
            Ctor := M;
         end if;
         M := Nd (M).Next;
      end loop;
      if Ctor /= 0 then
         Function_Value (Nd (Ctor).B, CS, Name, Closure => False);
         Info := Pg.Func_Count;
      else
         --  The default constructor, in line (jumped over).
         declare
            J : Natural;
         begin
            Pg.Func_Count := Pg.Func_Count + 1;
            Info := Pg.Func_Count;
            Pg.Funcs (Info) := (Name => Name, Is_Strict => True, Uses_Arguments => X.B /= 0, others => <>);
            Emit (Jump);
            J := Pg.Code_Count;
            Pg.Funcs (Info).First := Here;
            if X.B /= 0 then
               Emit (Load_Arguments);
               Emit (Super_Call_Spread, N => N);
               Emit (Pop);
            end if;
            Emit (Push_Undefined);
            Emit (Return_Op);
            Pg.Funcs (Info).Last := Pg.Code_Count;
            Patch (J, Here);
         end;
      end if;
      Pg.Funcs (Info).Is_Class_Ctor := True;
      Pg.Funcs (Info).Is_Derived := X.B /= 0;
      Emit (Make_Class, Info, (if X.B /= 0 then 1 else 0), N => N);   --  [F P]
      M := X.C;
      while M /= 0 and then not Failed loop
         if Kind (M) = Method_Definition and then Nd (M).Var /= Init
           and then (Nd (M).Static or else not Is_Private (Nd (M).A))
         then
            if Nd (M).Static then
               Emit (Swap);
            end if;
            Define_Method (M, CS, 1);
            if Nd (M).Static then
               Emit (Swap);
            end if;
         end if;
         M := Nd (M).Next;
      end loop;
      --  The class has its name once the methods' keys are worked out.
      if X.A /= 0 then
         Emit (Swap);
         Emit_Store_Atom (Name_Of (X.A), CS, N, True);
         Emit (Swap);
      end if;
      if Has_Members (N, False) then
         Emit (Make_Closure, Field_Function (N, False));
         Emit (Set_Field_Init);
      end if;
      Emit (Pop);   --  [F]
      if Has_Members (N, True) then
         Emit (Dup);
         Emit (Make_Closure, Field_Function (N, True));
         Emit (Swap);
         Emit (Call, 0, N => N);
         Emit (Pop);
      end if;
      Leave_Scope (CS);
   end Class_Value;

   --  A class's field initialiser: this is the new object (or, static,
   --  the class).
   procedure Field_Code (C : Node_Id; Info : Natural; Static : Boolean) is
      FS : constant Natural := (if Static then Static_Scope (C) else Inst_Scope (C));
      M  : Node_Id := Nd (C).C;
   begin
      Pg.Funcs (Info).First := Here;
      Pg.Funcs (Info).Is_Strict := True;
      Pg.Funcs (Info).Is_Method := True;
      Pg.Funcs (Info).Ctx_Slots := (if Scopes (FS).Has_Context then Scopes (FS).Ctx_Count else 0);
      Target_Top := 0;
      if not Static then
         --  Private methods and accessors first, then the fields.
         while M /= 0 loop
            if Kind (M) = Method_Definition and then not Nd (M).Static and then Is_Private (Nd (M).A)
            then
               Emit (Load_This);
               Define_Method (M, FS, 1);
               Emit (Pop);
            end if;
            M := Nd (M).Next;
         end loop;
         M := Nd (C).C;
      end if;
      while M /= 0 and then not Failed loop
         if Nd (M).Static = Static and then Kind (M) = Field_Definition then
            if Nd (M).Flag then
               Fail (Unsupported, M, "a computed field name is not supported yet");
               return;
            end if;
            declare
               Ka : constant Atom := Key_Atom (Nd (M).A);
            begin
               Emit (Load_This);
               if Nd (M).B /= 0 then
                  Named_Expression (Nd (M).B, FS, Ka);
               else
                  Emit (Push_Undefined);
               end if;
               Emit (Define_Named, Ka, (if Is_Private (Nd (M).A) then 1 else 0), N => M);
               Emit (Pop);
            end;
         elsif Static and then Kind (M) = Static_Block then
            declare
               B : constant Natural := Scope_Of (M);
            begin
               Enter_Scope (B, Nd (M).A, True);
               Statements (Nd (M).A, B);
               Leave_Scope (B);
            end;
         end if;
         M := Nd (M).Next;
      end loop;
      Emit (Push_Undefined);
      Emit (Return_Op);
      Pg.Funcs (Info).Last := Pg.Code_Count;
      Pg.Funcs (Info).Registers := Scopes (FS).Registers;
   end Field_Code;

   --  The code of the function N (queued with its Function_Info).
   procedure Function_Code (N : Node_Id; Info : Natural) is
      F      : constant Natural := Scope_Of (N);
      X      : constant Node := Nd (N);
      Params : constant Node_Id := Nd (X.B).A;
      P      : Node_Id := Params;
      K      : Natural := 0;
      Simple : Boolean := True;
      Length : Natural := 0;
      Saw_Default : Boolean := False;
   begin
      Pg.Funcs (Info).First := Here;
      Pg.Funcs (Info).Is_Arrow := X.Kind = Arrow_Function;
      Pg.Funcs (Info).Is_Strict := Scopes (F).Strict;
      Pg.Funcs (Info).Node := N;
      Pg.Funcs (Info).Uses_Arguments := Scopes (F).Uses_Arguments;
      Pg.Funcs (Info).Ctx_Slots := (if Scopes (F).Has_Context then Scopes (F).Ctx_Count else 0);
      while P /= 0 loop
         K := K + 1;
         if Kind (P) /= Identifier then
            Simple := False;
         end if;
         if Kind (P) in Assignment_Expression | Spread_Element then
            Saw_Default := True;
         elsif not Saw_Default then
            Length := Length + 1;
         end if;
         if Kind (P) = Spread_Element then
            Pg.Funcs (Info).Has_Rest := True;
         end if;
         P := Nd (P).Next;
      end loop;
      Pg.Funcs (Info).Params := K;
      Pg.Funcs (Info).Length := Length;
      Pg.Funcs (Info).Simple_Params := Simple;
      Target_Top := 0;
      --  The arguments object, when it is used.
      if Scopes (F).Uses_Arguments then
         declare
            A : constant Natural := Find_In (F, Atom_Of ("arguments"));
         begin
            if A /= 0 then
               Emit (Load_Arguments);
               if Names (A).Captured then
                  Emit (Store_Ctx, 0, Names (A).Slot);
               else
                  Emit (Store_Local, Names (A).Reg);
               end if;
               Emit (Pop);
            end if;
         end;
      end if;
      --  A named function expression's own name, when a closure inside uses it.
      if X.Kind = Function_Expression and then X.A /= 0 then
         declare
            C : constant Natural := Find_In (F, Name_Of (X.A));
         begin
            if C /= 0 and then Names (C).Kind = N_Callee and then Names (C).Captured then
               Emit (Load_Callee);
               Emit (Store_Ctx, 0, Names (C).Slot);
               Emit (Pop);
            end if;
         end;
      end if;
      --  The parameters: argument K is in register K - 1.
      P := Params;
      K := 0;
      while P /= 0 loop
         if Kind (P) = Identifier then
            declare
               Nm : constant Natural := Find_In (F, Name_Of (P));
            begin
               --  The name's register is not the argument's when two
               --  parameters share a name; the last wins.
               if Nm /= 0 then
                  if Names (Nm).Captured then
                     Emit (Load_Local, K);
                     Emit (Store_Ctx, 0, Names (Nm).Slot);
                     Emit (Pop);
                  elsif Names (Nm).Reg /= K then
                     Emit (Load_Local, K);
                     Emit (Store_Local, Names (Nm).Reg);
                     Emit (Pop);
                  end if;
               end if;
            end;
         else
            Emit (Load_Local, K);
            if Kind (P) = Spread_Element then
               Bind_Pattern (Nd (P).A, F, True);
            else
               Bind_Pattern (P, F, True);
            end if;
         end if;
         K := K + 1;
         P := Nd (P).Next;
      end loop;
      if Kind (X.C) = Block then
         Enter_Scope (F, Nd (X.C).A, True);
         Statements (Nd (X.C).A, F);
         Emit (Push_Undefined);
         Emit (Return_Op);
      else
         Expression (X.C, F);
         Emit (Return_Op);
      end if;
      Pg.Funcs (Info).Last := Pg.Code_Count;
      Pg.Funcs (Info).Registers := Scopes (F).Registers;
   end Function_Code;

   --  Join the common runs of instructions from From on (see Bytecode).
   procedure Join (P : in out Program; From : Positive) is
      K : Positive := From;
   begin
      while K < P.Code_Count loop
         declare
            I : Instruction renames P.Code (K);
            J : Instruction renames P.Code (K + 1);
         begin
            case I.Code is
               when Load_Local =>
                  if J.Code = Inc and then K + 2 <= P.Code_Count and then P.Code (K + 2).Code = Put_Local
                    and then P.Code (K + 2).A = I.A
                  then
                     I.Code := Inc_Local;
                  elsif J.Code = Load_Local
                    and then not (K + 2 <= P.Code_Count and then P.Code (K + 2).Code in Inc | Push_Number)
                  then
                     I.Code := Load_Two_Locals;
                     K := K + 1;
                  elsif J.Code = Push_Number then
                     I.Code := Load_Local_Number;
                     K := K + 1;
                  end if;
               when Put_Local =>
                  if J.Code = Load_Local
                    and then not (K + 2 <= P.Code_Count and then P.Code (K + 2).Code in Inc | Push_Number | Load_Local)
                  then
                     I.Code := Put_Load_Local;
                     K := K + 1;
                  end if;
               when Push_Empty =>
                  if J.Code = Put_Local then
                     I.Code := Clear_Local;
                     I.A := J.A;
                     K := K + 1;
                  end if;
               when Load_Ctx =>
                  if J.Code = Check_Ctx then
                     I.Code := Load_Checked_Ctx;
                     K := K + 1;
                  end if;
               when others =>
                  null;
            end case;
         end;
         K := K + 1;
      end loop;
   end Join;

   procedure Compile
     (S      : Text;
      T      : Tree;
      Root   : Node_Id;
      H      : in out Store;
      P      : in out Program;
      Status : out Compile_Status;
      At_Pos : out Natural;
      Why    : out String;
      Why_Last : out Natural;
      Module : Boolean := False)
   is
      Script     : Natural;
      First_Func : constant Positive := P.Func_Count + 1;
      First_Code : constant Positive := P.Code_Count + 1;

      --  Every name a pattern binds, captured (an export's getter reads it).
      procedure Capture_Pattern (P : Node_Id) is
         E : Node_Id;
      begin
         case Kind (P) is
            when Identifier =>
               declare
                  K : constant Natural := Find_In (Script, Name_Of (P));
               begin
                  if K /= 0 then
                     Names (K).Captured := True;
                  end if;
               end;
            when Assignment_Expression | Spread_Element =>
               Capture_Pattern (Nd (P).A);
            when Array_Expression =>
               E := Nd (P).A;
               while E /= 0 loop
                  if Kind (E) /= Hole then
                     Capture_Pattern (E);
                  end if;
                  E := Nd (E).Next;
               end loop;
            when Object_Expression =>
               E := Nd (P).A;
               while E /= 0 loop
                  Capture_Pattern ((if Kind (E) = Spread_Element then E else Nd (E).B));
                  E := Nd (E).Next;
               end loop;
            when others =>
               null;
         end case;
      end Capture_Pattern;

      procedure Capture (A : Atom) is
         K : constant Natural := Find_In (Script, A);
      begin
         if K /= 0 and then Names (K).Kind /= N_Import then
            Names (K).Captured := True;
         end if;
      end Capture;

      --  The names an export declaration binds, captured.
      procedure Capture_Declaration (D : Node_Id) is
         DD : Node_Id;
      begin
         case Kind (D) is
            when Var_Declaration =>
               DD := Nd (D).A;
               while DD /= 0 loop
                  Capture_Pattern (Nd (DD).A);
                  DD := Nd (DD).Next;
               end loop;
            when Function_Declaration | Class_Declaration =>
               Capture ((if Nd (D).A /= 0 then Name_Of (Nd (D).A) else Default_Atom));
            when others =>
               Capture (Default_Atom);
         end case;
      end Capture_Declaration;

      --  [ns] -> [ns]: a live getter for the export E of the local A.
      procedure Export_Local (E : Atom; A : Atom; At_N : Node_Id) is
         K : constant Natural := Find_In (Script, A);
      begin
         if K = 0 then
            Fail (Early_Error, At_N, "Export '" & To_UTF8 (Hp.all, A) & "' is not defined in module");
         elsif Names (K).Kind = N_Import then
            declare
               H : constant Natural := Names (K).Import_Of;
            begin
               if Names (H).Captured then
                  Emit (Load_Ctx, Depth_To (Script, H), Names (H).Slot);
               else
                  Emit (Load_Local, Names (H).Reg);
               end if;
               if Names (K).Import_Key = 0 then
                  Emit (Define_Named, E, 0);
               else
                  Emit (Export_From, E, Names (K).Import_Key);
                  Emit (Pop);
               end if;
            end;
         else
            Emit (Export_Binding, E, Names (K).Slot, Depth_To (Script, K));
         end if;
      end Export_Local;

      procedure Export_Pattern (P : Node_Id) is
         E : Node_Id;
      begin
         case Kind (P) is
            when Identifier =>
               Export_Local (Name_Of (P), Name_Of (P), P);
            when Assignment_Expression | Spread_Element =>
               Export_Pattern (Nd (P).A);
            when Array_Expression =>
               E := Nd (P).A;
               while E /= 0 loop
                  if Kind (E) /= Hole then
                     Export_Pattern (E);
                  end if;
                  E := Nd (E).Next;
               end loop;
            when Object_Expression =>
               E := Nd (P).A;
               while E /= 0 loop
                  Export_Pattern ((if Kind (E) = Spread_Element then E else Nd (E).B));
                  E := Nd (E).Next;
               end loop;
            when others =>
               null;
         end case;
      end Export_Pattern;

      --  The module's prologue: its imports, then its namespace's exports.
      procedure Module_Prologue (Root : Node_Id) is
         E : Node_Id := Nd (Root).A;
      begin
         while E /= 0 loop
            if Kind (E) = Import_Declaration then
               Emit (Push_Module, Key_Atom (Nd (E).C), N => E);
               Emit_Store_Atom (Import_Atom (E), Script, E, True);
               Emit (Pop);
            end if;
            E := Nd (E).Next;
         end loop;
         Emit (Load_Namespace);
         E := Nd (Root).A;
         while E /= 0 and then not Failed loop
            case Kind (E) is
               when Export_Named =>
                  if Nd (E).C /= 0 then
                     Emit (Push_Module, Key_Atom (Nd (E).C), N => E);
                     declare
                        Sp : Node_Id := Nd (E).B;
                     begin
                        while Sp /= 0 loop
                           Emit (Export_From, Key_Atom (Nd (Sp).B), Key_Atom (Nd (Sp).A), N => Sp);
                           Sp := Nd (Sp).Next;
                        end loop;
                     end;
                     Emit (Pop);
                  elsif Nd (E).A /= 0 then
                     declare
                        D : constant Node_Id := Nd (E).A;
                        DD : Node_Id;
                     begin
                        case Kind (D) is
                           when Var_Declaration =>
                              DD := Nd (D).A;
                              while DD /= 0 loop
                                 Export_Pattern (Nd (DD).A);
                                 DD := Nd (DD).Next;
                              end loop;
                           when others =>
                              Export_Local (Name_Of (Nd (D).A), Name_Of (Nd (D).A), D);
                        end case;
                     end;
                  else
                     declare
                        Sp : Node_Id := Nd (E).B;
                     begin
                        while Sp /= 0 loop
                           Export_Local (Key_Atom (Nd (Sp).B), Name_Of (Nd (Sp).A), Sp);
                           Sp := Nd (Sp).Next;
                        end loop;
                     end;
                  end if;
               when Export_Default =>
                  declare
                     D : constant Node_Id := Nd (E).A;
                  begin
                     Export_Local (Atom_Of ("default"),
                                   (if Kind (D) in Function_Declaration | Class_Declaration and then Nd (D).A /= 0
                                    then Name_Of (Nd (D).A) else Default_Atom), E);
                  end;
               when Export_All =>
                  Emit (Push_Module, Key_Atom (Nd (E).C), N => E);
                  if Nd (E).A /= 0 then
                     Emit (Define_Named, Key_Atom (Nd (E).A), 0);
                  else
                     Emit (Export_Star);
                  end if;
               when others =>
                  null;
            end case;
            E := Nd (E).Next;
         end loop;
         Emit (Pop);
      end Module_Prologue;
   begin
      Src := S'Unrestricted_Access;
      Tr := T'Unrestricted_Access;
      Hp := H'Unrestricted_Access;
      Pg := P'Unrestricted_Access;
      Is_Module := Module;
      Default_Atom := Atom_Of ("*default*");
      Failed := False;
      Fail_Last := 0;
      Scope_Count := 0;
      Name_Count := 0;
      Queue_Head := 0;
      Queue_Tail := 0;
      Target_Top := 0;
      Chain_Jumps := 0;
      Last_Label := 0;
      Why := [others => ' '];
      --  Pass 1.
      Global_Vars := 0;
      New_Scope ((if Module then Function_Scope else Script_Scope), 0, Root, Script);
      Scopes (Script).Strict := Module or else Has_Use_Strict (Nd (Root).A);
      New_Scope (Block_Scope, 0, 0, Global_Vars);
      declare
         E : Node_Id := Nd (Root).A;
      begin
         while E /= 0 loop
            Hoist_Vars (E, Script);
            E := Nd (E).Next;
         end loop;
      end;
      Declare_Lexical (Nd (Root).A, Script, Module);
      Resolve_List (Nd (Root).A, Script);
      if Module then
         declare
            E : Node_Id := Nd (Root).A;
         begin
            while E /= 0 loop
               case Kind (E) is
                  when Export_Named =>
                     if Nd (E).A /= 0 then
                        Capture_Declaration (Nd (E).A);
                     elsif Nd (E).C = 0 then
                        declare
                           Sp : Node_Id := Nd (E).B;
                        begin
                           while Sp /= 0 loop
                              Capture (Name_Of (Nd (Sp).A));
                              Sp := Nd (Sp).Next;
                           end loop;
                        end;
                     end if;
                  when Export_Default =>
                     Capture_Declaration (Nd (E).A);
                  when others =>
                     null;
               end case;
               E := Nd (E).Next;
            end loop;
         end;
      end if;
      Place_Names;
      --  Pass 2: the script, then every function in the order met.
      if not Failed then
         P.Func_Count := P.Func_Count + 1;
         P.Main := P.Func_Count;
         P.Funcs (P.Main) := (others => <>);
         P.Funcs (P.Main).First := Here;
         P.Funcs (P.Main).Is_Strict := Scopes (Script).Strict;
         declare
            K : Natural := Scopes (Global_Vars).First_Name;
         begin
            while K /= 0 loop
               Emit (Declare_Global, Names (K).Name, 0);
               K := Names (K).Next;
            end loop;
         end;
         Enter_Scope (Script, Nd (Root).A, True);
         if Module then
            Module_Prologue (Root);
         end if;
         Statements (Nd (Root).A, Script);
         Emit (Push_Undefined);
         Emit (Return_Op);
         P.Funcs (P.Main).Last := P.Code_Count;
         --  A module that awaits at its top level (16.2.1.5.3) runs as an
         --  async function: its evaluation is a promise.
         if Module then
            for K in P.Funcs (P.Main).First .. P.Funcs (P.Main).Last loop
               if P.Code (K).Code = Await_Op then
                  P.Funcs (P.Main).Is_Async := True;
               end if;
            end loop;
         end if;
         P.Funcs (P.Main).Registers := Scopes (Script).Registers;
         P.Funcs (P.Main).Ctx_Slots := (if Scopes (Script).Has_Context then Scopes (Script).Ctx_Count else 0);
         while Queue_Head < Queue_Tail and then not Failed loop
            Queue_Head := Queue_Head + 1;
            if Queue (Queue_Head).Fields then
               Field_Code (Queue (Queue_Head).N, Queue (Queue_Head).Info, Queue (Queue_Head).Static);
            else
               Function_Code (Queue (Queue_Head).N, Queue (Queue_Head).Info);
            end if;
         end loop;
      end if;
      Join (P, First_Code);
      for F in First_Func .. P.Func_Count loop
         P.Funcs (F).Plain_Call := not (P.Funcs (F).Uses_Arguments or else P.Funcs (F).Has_Rest
                                        or else P.Funcs (F).Is_Generator or else P.Funcs (F).Is_Async);
      end loop;
      Status := (if Failed then Fail_Kind elsif H.Full then Too_Large else Ok);
      At_Pos := Fail_Pos;
      Why_Last := Fail_Last;
      Why (1 .. Fail_Last) := Fail_Why (1 .. Fail_Last);
   end Compile;

end Interpres.Compiler;
