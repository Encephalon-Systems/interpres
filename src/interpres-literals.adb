with Interpres.UTF8; use Interpres.UTF8;

package body Interpres.Literals with SPARK_Mode is

   function Hex (B : Byte) return Integer is
     (case B is
         when 16#30# .. 16#39# => Integer (B) - 16#30#,
         when 16#41# .. 16#46# => Integer (B) - 16#41# + 10,
         when 16#61# .. 16#66# => Integer (B) - 16#61# + 10,
         when others => -1)
   with Post => Hex'Result in -1 .. 15;

   function Is_Char (B : Byte; C : Character) return Boolean is (B = Byte (Character'Pos (C)));

   procedure String_Value
     (S       : Text;
      First   : Positive;
      Last    : Positive;
      U       : out Unit_Array;
      Count   : out Natural;
      Legacy  : out Boolean;
      Result  : out Literal_Status)
   is
      I : Positive := First + 1;   --  past the opening quote

      --  Append C, which came from bytes I0 .. I (so there is room: the units
      --  never outnumber the bytes read).
      procedure Put (C : Code_Point; I0 : Positive)
      with Pre  => I0 > First and then I0 <= I and then Count <= I0 - First - 1 and then Units_Of (C) <= I - I0 + 1
                   and then I < Last and then U'First = 1 and then U'Last >= Last - First,
           Post => Count <= I - First
      is
      begin
         Append (U, Count, C);
      end Put;
   begin
      U := [others => 0];
      Count := 0;
      Legacy := False;
      Result := Ok;
      while I < Last loop
         pragma Loop_Invariant (I in First + 1 .. Last - 1 and then Count <= I - First - 1);
         pragma Loop_Variant (Increases => I);
         declare
            I0 : constant Positive := I;
            B  : constant Byte := S (I);
         begin
            if not Is_Char (B, '\') then
               declare
                  L : constant Natural := Form_Length (S, I);
                  C : Scalar;
                  N : Natural;
               begin
                  if L = 0 or else L - 1 > Last - 1 - I then
                     Result := Bad_Text;
                     return;
                  end if;
                  Decode (S, I, C, N);
                  I := I + L - 1;
                  Put (C, I0);
               end;
            elsif I + 1 >= Last then
               Result := Bad_Escape;   --  cannot be: the lexer ends a literal at an unescaped quote
               return;
            else
               I := I + 1;
               declare
                  E : constant Byte := S (I);
               begin
                  if Is_Char (E, 'n') then
                     Put (16#0A#, I0);
                  elsif Is_Char (E, 't') then
                     Put (16#09#, I0);
                  elsif Is_Char (E, 'r') then
                     Put (16#0D#, I0);
                  elsif Is_Char (E, 'b') then
                     Put (16#08#, I0);
                  elsif Is_Char (E, 'f') then
                     Put (16#0C#, I0);
                  elsif Is_Char (E, 'v') then
                     Put (16#0B#, I0);
                  elsif E = 16#0A# then
                     null;   --  a line continuation: nothing
                  elsif E = 16#0D# then
                     if I + 1 < Last and then S (I + 1) = 16#0A# then
                        I := I + 1;   --  CR LF, one line terminator
                     end if;
                  elsif E in 16#30# .. 16#37# then
                     --  \0 alone is NUL; otherwise a legacy octal escape: up to
                     --  three digits, at most 377.
                     declare
                        V : Natural := Natural (E) - 16#30#;
                     begin
                        if V /= 0 or else (I + 1 < Last and then S (I + 1) in 16#30# .. 16#39#) then
                           Legacy := True;
                        end if;
                        if I + 1 < Last and then S (I + 1) in 16#30# .. 16#37# then
                           I := I + 1;
                           V := V * 8 + Natural (S (I)) - 16#30#;
                           if Natural (E) - 16#30# <= 3 and then I + 1 < Last and then S (I + 1) in 16#30# .. 16#37#
                           then
                              I := I + 1;
                              V := V * 8 + Natural (S (I)) - 16#30#;
                           end if;
                        end if;
                        pragma Assert (V <= 255);
                        Put (V, I0);
                     end;
                  elsif E in 16#38# .. 16#39# then
                     Legacy := True;   --  \8 and \9 are themselves
                     Put (Natural (E), I0);
                  elsif Is_Char (E, 'x') then
                     if I + 2 < Last and then Hex (S (I + 1)) >= 0 and then Hex (S (I + 2)) >= 0 then
                        I := I + 2;
                        Put (Hex (S (I - 1)) * 16 + Hex (S (I)), I0);
                     else
                        Result := Bad_Escape;
                        return;
                     end if;
                  elsif Is_Char (E, 'u') then
                     if I + 1 < Last and then Is_Char (S (I + 1), '{') then
                        declare
                           V : Natural := 0;
                           J : Positive := I + 2;
                        begin
                           while J < Last and then Hex (S (J)) >= 0 loop
                              pragma Loop_Invariant (J in I + 2 .. Last - 1 and then V <= 16#10_FFFF#);
                              pragma Loop_Variant (Increases => J);
                              V := V * 16 + Hex (S (J));
                              if V > 16#10_FFFF# then
                                 Result := Bad_Escape;
                                 return;
                              end if;
                              J := J + 1;
                           end loop;
                           if J = I + 2 or else J >= Last or else not Is_Char (S (J), '}') then
                              Result := Bad_Escape;
                              return;
                           end if;
                           I := J;
                           pragma Assert (I - I0 + 1 >= 5);
                           Put (V, I0);
                        end;
                     elsif I + 4 < Last
                       and then (for all K in 1 .. 4 => Hex (S (I + K)) >= 0)
                     then
                        declare
                           V : constant Natural :=
                             ((Hex (S (I + 1)) * 16 + Hex (S (I + 2))) * 16 + Hex (S (I + 3))) * 16 + Hex (S (I + 4));
                        begin
                           I := I + 4;
                           Put (V, I0);
                        end;
                     else
                        Result := Bad_Escape;
                        return;
                     end if;
                  else
                     --  A NonEscapeCharacter, or LS or PS (a line continuation):
                     --  itself, or nothing.
                     declare
                        L : constant Natural := Form_Length (S, I);
                        C : Scalar;
                        N : Natural;
                     begin
                        if L = 0 or else L - 1 > Last - 1 - I then
                           Result := Bad_Text;
                           return;
                        end if;
                        Decode (S, I, C, N);
                        I := I + L - 1;
                        if C not in 16#2028# | 16#2029# then
                           Put (C, I0);
                        end if;
                     end;
                  end if;
               end;
            end if;
            I := I + 1;
         end;
      end loop;
   end String_Value;

end Interpres.Literals;
