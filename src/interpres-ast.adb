package body Interpres.AST with SPARK_Mode is

   procedure Add (T : in out Tree; N : Node; Id : out Node_Id) is
   begin
      if T.Count = T.Capacity then
         Id := 0;
         return;
      end if;
      T.Count := T.Count + 1;
      T.Nodes (T.Count) := N;
      Id := T.Count;
   end Add;

   procedure Set_Mark (T : in out Tree; N : Real_Node; Which : Mark; Value : Boolean) is
   begin
      case Which is
         when Parens_Mark => T.Nodes (N).Parens := Value;
         when Cover_Mark  => T.Nodes (N).Cover := Value;
         when Static_Mark => T.Nodes (N).Static := Value;
      end case;
   end Set_Mark;

   procedure Set_B (T : in out Tree; N : Real_Node; B : Node_Id) is
   begin
      T.Nodes (N).B := B;
   end Set_B;

   procedure Link (T : in out Tree; From, To : Real_Node) is
   begin
      T.Nodes (From).Next := To;
   end Link;

end Interpres.AST;
