with Ada.Calendar;
with Interpres.Zones;

--  Date (21.4): a time value in ms since 1970 (UTC), NaN when invalid.
--  Local time follows the system's zone file (TZif), and its POSIX rule
--  past the file's last transition.
separate (Interpres.VM)
procedure Date_Native
  (Id : Native_Id; This : Value; First : Natural; Argc : Natural; Construct : Boolean; R : out Value)
is
   MS_Day : constant := 86_400_000.0;

   function Arg (K : Positive) return Value is
     (if K <= Argc then Stack (First + K - 1) else Undefined_Value);

   function Arg_Number (K : Positive) return Long_Float is
      V : Value;
   begin
      To_Number (Arg (K), V);
      return LF (V);
   end Arg_Number;

   function Is_NaN (X : Long_Float) return Boolean is (X /= X);
   function Finite (X : Long_Float) return Boolean is (X = X and then abs X <= Long_Float'Last);
   NaN : constant Long_Float := LF (NaN_Value);

   use Interpres.Zones;


   function Day_Of (T : Long_Float) return Long_Long_Integer is
     (Long_Long_Integer (Long_Float'Floor (T / MS_Day)));

   function Time_Clip (T : Long_Float) return Long_Float is
     (if not Finite (T) or else abs T > 8.64E15 then NaN else Long_Float'Truncation (T) + 0.0);

   ------------------------------------------------------------------ zone

   function Offset_Of (T_UTC : Long_Float) return Long_Float;   --  ms to add to UTC
   function Zone_Name (T_UTC : Long_Float) return String;


   function Offset_Of (T_UTC : Long_Float) return Long_Float is
      Off : Long_Long_Integer;
      Dst : Boolean;
      A   : String (1 .. 8);
      L   : Natural;
   begin
      if not Finite (T_UTC) then
         return 0.0;
      end if;
      Zone_At (Local, Long_Long_Integer (Long_Float'Floor (T_UTC / 1000.0)), Off, Dst, A, L);
      return Long_Float (Off) * 1000.0;
   end Offset_Of;

   function Zone_Name (T_UTC : Long_Float) return String is
      Off : Long_Long_Integer;
      Dst : Boolean;
      A   : String (1 .. 8);
      L   : Natural;
   begin
      Zone_At (Local, Long_Long_Integer (Long_Float'Floor (T_UTC / 1000.0)), Off, Dst, A, L);
      declare
         N : constant String := A (1 .. L);
      begin
         return (if N = "UTC" then "Coordinated Universal Time"
                 elsif N = "GMT" then "Greenwich Mean Time"
                 elsif N = "CST" then "Central Standard Time" elsif N = "CDT" then "Central Daylight Time"
                 elsif N = "EST" then "Eastern Standard Time" elsif N = "EDT" then "Eastern Daylight Time"
                 elsif N = "MST" then "Mountain Standard Time" elsif N = "MDT" then "Mountain Daylight Time"
                 elsif N = "PST" then "Pacific Standard Time" elsif N = "PDT" then "Pacific Daylight Time"
                 elsif N = "BST" then "British Summer Time"
                 elsif N = "CET" then "Central European Standard Time"
                 elsif N = "CEST" then "Central European Summer Time"
                 else N);
      end;
   end Zone_Name;

   function Local_Time (T : Long_Float) return Long_Float is (T + Offset_Of (T));

   --  UTC (t) of a local time (21.4.1.26).
   function UTC_Of (L : Long_Float) return Long_Float is
      Guess : constant Long_Float := L - Offset_Of (L);
   begin
      if not Finite (L) then
         return NaN;
      end if;
      return L - Offset_Of (Guess);
   end UTC_Of;

   ------------------------------------------------------------------ parts

   type Parts is record
      Y, Mo, D, H, Mi, S, Ms, WD : Long_Long_Integer := 0;
   end record;

   function Split (T : Long_Float) return Parts is
      P   : Parts;
      Day : constant Long_Long_Integer := Day_Of (T);
      In_Day : constant Long_Long_Integer := Long_Long_Integer (T - Long_Float (Day) * MS_Day);
   begin
      Civil_From_Days (Day, P.Y, P.Mo, P.D);
      P.H := In_Day / 3_600_000;
      P.Mi := (In_Day / 60_000) mod 60;
      P.S := (In_Day / 1000) mod 60;
      P.Ms := In_Day mod 1000;
      P.WD := (Day + 4) mod 7;
      return P;
   end Split;

   --  MakeDate (MakeDay (y, m, d), MakeTime (h, mi, s, ms)), m 0-based.
   function Make (Y, Mo, D, H, Mi, S, Ms : Long_Float) return Long_Float is
   begin
      if not (Finite (Y) and then Finite (Mo) and then Finite (D) and then Finite (H) and then Finite (Mi)
              and then Finite (S) and then Finite (Ms))
        or else abs Y > 400_000.0 or else abs Mo > 4_800_000.0 or else abs D > 1.0E9
      then
         return NaN;
      end if;
      declare
         YI  : constant Long_Long_Integer := Long_Long_Integer (Long_Float'Truncation (Y));
         Mon : constant Long_Long_Integer := Long_Long_Integer (Long_Float'Truncation (Mo));
         YM  : constant Long_Long_Integer := YI + Floor_Div (Mon, 12);
         MN  : constant Long_Long_Integer := Mon mod 12;
         Day : constant Long_Float :=
           Long_Float (Days_From_Civil (YM, MN + 1, 1)) + Long_Float'Truncation (D) - 1.0;
         Tm  : constant Long_Float :=
           Long_Float'Truncation (H) * 3_600_000.0 + Long_Float'Truncation (Mi) * 60_000.0
           + Long_Float'Truncation (S) * 1000.0 + Long_Float'Truncation (Ms);
      begin
         return Day * MS_Day + Tm;
      end;
   end Make;

   function Pad (N : Long_Long_Integer; W : Positive) return String is
      Img : constant String := Long_Long_Integer'Image (abs N);
      S   : constant String := Img (Img'First + 1 .. Img'Last);
   begin
      return (if S'Length >= W then S else [1 .. W - S'Length => '0'] & S);
   end Pad;

   Day_Names   : constant array (0 .. 6) of String (1 .. 3) := ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
   Month_Names : constant array (1 .. 12) of String (1 .. 3) :=
     ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

   function Year_Text (Y : Long_Long_Integer) return String is
     ((if Y < 0 then "-" else "") & Pad (Y, 4));

   function ISO (T : Long_Float) return String is
      P : constant Parts := Split (T);
   begin
      return (if P.Y in 0 .. 9999 then Pad (P.Y, 4) elsif P.Y < 0 then "-" & Pad (P.Y, 6) else "+" & Pad (P.Y, 6))
        & "-" & Pad (P.Mo, 2) & "-" & Pad (P.D, 2) & "T" & Pad (P.H, 2) & ":" & Pad (P.Mi, 2) & ":" & Pad (P.S, 2)
        & "." & Pad (P.Ms, 3) & "Z";
   end ISO;

   function Offset_Text (T : Long_Float; Colon : Boolean := False) return String is
      O : constant Long_Long_Integer := Long_Long_Integer (Offset_Of (T) / 60_000.0);
   begin
      return (if O < 0 then "-" else "+") & Pad (abs O / 60, 2) & (if Colon then ":" else "") & Pad (abs O mod 60, 2);
   end Offset_Text;

   function Date_Part (P : Parts) return String is
     (Day_Names (Natural (P.WD)) & " " & Month_Names (Natural (P.Mo)) & " " & Pad (P.D, 2) & " " & Year_Text (P.Y));

   function Time_Part (T : Long_Float; P : Parts) return String is
     (Pad (P.H, 2) & ":" & Pad (P.Mi, 2) & ":" & Pad (P.S, 2) & " GMT" & Offset_Text (T) & " (" & Zone_Name (T) & ")");

   function Locale_Date (P : Parts) return String is
     (Pad (P.Mo, 1) & "/" & Pad (P.D, 1) & "/" & Pad (P.Y, 1));

   function Locale_Time (P : Parts) return String is
     (Pad ((if P.H mod 12 = 0 then 12 else P.H mod 12), 1) & ":" & Pad (P.Mi, 2) & ":" & Pad (P.S, 2)
      & (if P.H < 12 then " AM" else " PM"));

   ------------------------------------------------------------------ parse

   function Parse (Text : String) return Long_Float is
      S : constant String := Text;
      J : Natural := S'First;

      function Read_Digits (N : Positive; V : out Long_Long_Integer) return Boolean is
      begin
         V := 0;
         for K in 1 .. N loop
            if J > S'Last or else S (J) not in '0' .. '9' then
               return False;
            end if;
            V := V * 10 + Character'Pos (S (J)) - 48;
            J := J + 1;
         end loop;
         return True;
      end Read_Digits;

      function At_Char (C : Character) return Boolean is
      begin
         if J <= S'Last and then S (J) = C then
            J := J + 1;
            return True;
         end if;
         return False;
      end At_Char;

      Y, Mo, D, H, Mi, Sec, Ms : Long_Long_Integer := 0;
      Sign : Long_Long_Integer := 1;
      Local : Boolean := False;
      Off_Ms : Long_Float := 0.0;
   begin
      --  The ISO format (21.4.1.32), and the forms toString and toUTCString write.
      Mo := 1;
      D := 1;
      if J <= S'Last and then S (J) in '+' | '-' then
         Sign := (if S (J) = '-' then -1 else 1);
         J := J + 1;
         if not Read_Digits (6, Y) then
            return NaN;
         end if;
      elsif J + 3 <= S'Last and then S (J) in '0' .. '9' then
         if not Read_Digits (4, Y) then
            return NaN;
         end if;
      else
         --  Www Mmm DD YYYY HH:MM:SS GMT+hhmm, or Www, DD Mmm YYYY HH:MM:SS GMT.
         declare
            function Month_At (K : Natural) return Long_Long_Integer is
            begin
               if K + 2 <= S'Last then
                  for M in Month_Names'Range loop
                     if S (K .. K + 2) = Month_Names (M) then
                        return Long_Long_Integer (M);
                     end if;
                  end loop;
               end if;
               return 0;
            end Month_At;
         begin
            if S'Length < 15 then
               return NaN;
            end if;
            J := S'First + 3;
            if At_Char (',') then
               J := J + 1;
               if not Read_Digits (2, D) then
                  return NaN;
               end if;
               J := J + 1;
               Mo := Month_At (J);
               J := J + 4;
            else
               J := J + 1;
               Mo := Month_At (J);
               J := J + 4;
               if not Read_Digits (2, D) then
                  return NaN;
               end if;
               J := J + 1;
            end if;
            if Mo = 0 or else not Read_Digits (4, Y) then
               return NaN;
            end if;
            Local := True;
            if At_Char (' ') then
               if not (Read_Digits (2, H) and then At_Char (':') and then Read_Digits (2, Mi) and then At_Char (':')
                       and then Read_Digits (2, Sec))
               then
                  return NaN;
               end if;
               if At_Char (' ') and then J + 2 <= S'Last and then S (J .. J + 2) = "GMT" then
                  J := J + 3;
                  Local := False;
                  if J <= S'Last and then S (J) in '+' | '-' then
                     declare
                        Neg : constant Boolean := S (J) = '-';
                        OH, OM : Long_Long_Integer;
                     begin
                        J := J + 1;
                        if not (Read_Digits (2, OH) and then Read_Digits (2, OM)) then
                           return NaN;
                        end if;
                        Off_Ms := Long_Float (OH * 60 + OM) * 60_000.0 * (if Neg then -1.0 else 1.0);
                     end;
                  end if;
               end if;
            end if;
            declare
               T : constant Long_Float :=
                 Make (Long_Float (Y), Long_Float (Mo - 1), Long_Float (D), Long_Float (H), Long_Float (Mi),
                       Long_Float (Sec), 0.0);
            begin
               return Time_Clip ((if Local then UTC_Of (T) else T - Off_Ms));
            end;
         end;
      end if;
      Y := Y * Sign;
      if At_Char ('-') then
         if not Read_Digits (2, Mo) then
            return NaN;
         end if;
         if At_Char ('-') and then not Read_Digits (2, D) then
            return NaN;
         end if;
      end if;
      if J <= S'Last and then S (J) in 'T' | 't' | ' ' then
         J := J + 1;
         Local := True;
         if not (Read_Digits (2, H) and then At_Char (':') and then Read_Digits (2, Mi)) then
            return NaN;
         end if;
         if At_Char (':') then
            if not Read_Digits (2, Sec) then
               return NaN;
            end if;
            if At_Char ('.') or else At_Char (',') then
               declare
                  Scale : Long_Long_Integer := 100;
                  Any   : Boolean := False;
               begin
                  while J <= S'Last and then S (J) in '0' .. '9' loop
                     Ms := Ms + (Character'Pos (S (J)) - 48) * Scale;
                     Scale := Scale / 10;
                     J := J + 1;
                     Any := True;
                  end loop;
                  if not Any then
                     return NaN;
                  end if;
               end;
            end if;
         end if;
         if At_Char ('Z') or else At_Char ('z') then
            Local := False;
         elsif J <= S'Last and then S (J) in '+' | '-' then
            declare
               Neg : constant Boolean := S (J) = '-';
               OH, OM : Long_Long_Integer;
            begin
               J := J + 1;
               if not Read_Digits (2, OH) then
                  return NaN;
               end if;
               if At_Char (':') then
                  null;
               end if;
               if not Read_Digits (2, OM) then
                  return NaN;
               end if;
               Off_Ms := Long_Float (OH * 60 + OM) * 60_000.0 * (if Neg then -1.0 else 1.0);
               Local := False;
            end;
         end if;
      end if;
      if J <= S'Last or else Mo not in 1 .. 12 or else D not in 1 .. 31 or else H > 24 or else Mi > 59
        or else Sec > 59 or else (H = 24 and then (Mi > 0 or else Sec > 0 or else Ms > 0))
      then
         return NaN;
      end if;
      declare
         T : constant Long_Float :=
           Make (Long_Float (Y), Long_Float (Mo - 1), Long_Float (D), Long_Float (H), Long_Float (Mi),
                 Long_Float (Sec), Long_Float (Ms));
      begin
         return Time_Clip ((if Local then UTC_Of (T) else T - Off_Ms));
      end;
   end Parse;

   ------------------------------------------------------------------ methods

   function This_Time (T : out Long_Float) return Boolean is
   begin
      if This.Kind = Object_Value and then H.Objects (Oid (This)).Class = Date_Object then
         T := LF (H.Objects (Oid (This)).This_Value);
         return True;
      end if;
      Throw_Type ("this is not a Date object.");
      T := NaN;
      return False;
   end This_Time;

   procedure Store (T : Long_Float) is
      V : constant Long_Float := Time_Clip (T);
   begin
      H.Objects (Oid (This)).This_Value := Num (V);
      R := Num (V);
   end Store;

   function Args_Time return Long_Float is
      --  Date (y, m [, d, h, mi, s, ms]) and Date.UTC: the local or UTC date.
      Y : Long_Float := Arg_Number (1);
      V : array (2 .. 7) of Long_Float := [2 => 0.0, 3 => 1.0, others => 0.0];
   begin
      for K in 2 .. 7 loop
         if K <= Argc then
            V (K) := Arg_Number (K);
         end if;
      end loop;
      if Finite (Y) and then Long_Float'Truncation (Y) in 0.0 .. 99.0 then
         Y := 1900.0 + Long_Float'Truncation (Y);
      end if;
      return Make (Y, V (2), V (3), V (4), V (5), V (6), V (7));
   end Args_Time;

   function Str_Val (S : String) return Value is (New_String (S));

   function Time_Ms return Long_Float is
      use Ada.Calendar;
   begin
      return Long_Float'Floor (Long_Float (Clock - Time_Of (1970, 1, 1, 0.0)) * 1000.0);
   end Time_Ms;

   function Proto_For (Default : Object_Id) return Object_Id is
      P : Value;
   begin
      if Native_New_Target.Kind = Object_Value then
         Get (Native_New_Target, A_Prototype, P);
         if P.Kind = Object_Value then
            return Oid (P);
         end if;
      end if;
      return Default;
   end Proto_For;

   T : Long_Float;
begin
   R := Undefined_Value;
   case Id is
      when N_Zone_Offset =>
         --  __interpres_zone_offset (name, t): minutes east of UTC at t, or
         --  undefined for a zone this system does not have.
         declare
            S   : String_Id;
            T   : constant Long_Float := Arg_Number (2);
         begin
            To_String (Arg (1), S);
            if Pending or else not Finite (T) then
               return;
            end if;
            declare
               Z   : constant Zone_Access := Named (To_UTF8 (H.all, S));
               Off : Long_Long_Integer;
               Dst : Boolean;
               A   : String (1 .. 8);
               L   : Natural;
            begin
               if Z /= null then
                  Zone_At (Z, Long_Long_Integer (Long_Float'Floor (T / 1000.0)), Off, Dst, A, L);
                  R := Num (Long_Float (Off) / 60.0);
               end if;
            end;
         end;
      when N_Date =>
         if not Construct then
            declare
               Now : constant Long_Float := Long_Float'Floor (Time_Ms + Virtual_Now);
            begin
               R := Str_Val (Date_Part (Split (Local_Time (Now))) & " " & Time_Part (Now, Split (Local_Time (Now))));
            end;
            return;
         end if;
         if Argc = 0 then
            T := Long_Float'Floor (Time_Ms + Virtual_Now);
         elsif Argc = 1 then
            if Arg (1).Kind = Object_Value and then H.Objects (Oid (Arg (1))).Class = Date_Object then
               T := LF (H.Objects (Oid (Arg (1))).This_Value);
            else
               declare
                  P : Value;
               begin
                  To_Primitive (Arg (1), False, P);
                  if Pending then
                     return;
                  end if;
                  if P.Kind = String_Value then
                     T := Parse (To_UTF8 (H.all, Sid (P)));
                  else
                     declare
                        N : Value;
                     begin
                        To_Number (P, N);
                        T := LF (N);
                     end;
                  end if;
               end;
            end if;
         else
            T := UTC_Of (Args_Time);
         end if;
         if Pending then
            return;
         end if;
         declare
            O : Object_Id;
         begin
            New_Object (H.all, Date_Object, Proto_For (Date_Proto), O);
            H.Objects (O).This_Value := Num (Time_Clip (T));
            R := Obj (O);
         end;
      when N_Date_UTC =>
         R := Num (Time_Clip (Args_Time));
      when N_Date_Parse =>
         declare
            S : String_Id;
         begin
            To_String (Arg (1), S);
            if not Pending then
               R := Num (Parse (To_UTF8 (H.all, S)));
            end if;
         end;
      when N_Date_To_Primitive =>
         if This.Kind /= Object_Value then
            Throw_Type ("Date.prototype [ @@toPrimitive ] called on non-object");
            return;
         end if;
         declare
            Hint : String_Id;
         begin
            To_String (Arg (1), Hint);
            if To_UTF8 (H.all, Hint) = "number" then
               To_Primitive_Ordinary (This, False, R);
            elsif To_UTF8 (H.all, Hint) in "string" | "default" then
               To_Primitive_Ordinary (This, True, R);
            else
               Throw_Type ("Invalid hint: " & To_UTF8 (H.all, Hint));
            end if;
         end;
      when others =>
         if not This_Time (T) then
            return;
         end if;
         case Id is
            when N_Date_Get_Time | N_Date_Value_Of =>
               R := Num (T);
            when N_Date_Set_Time =>
               Store (Arg_Number (1));
            when N_Date_TZ_Offset =>
               R := (if Is_NaN (T) then Num (NaN) else Num (-Offset_Of (T) / 60_000.0));
            when N_Date_To_ISO | N_Date_To_JSON =>
               if Is_NaN (T) then
                  if Id = N_Date_To_JSON then
                     R := Null_Value;
                  else
                     Throw_Range ("Invalid time value");
                  end if;
               else
                  R := Str_Val (ISO (T));
               end if;
            when N_Date_To_String | N_Date_To_Date_String | N_Date_To_Time_String | N_Date_To_UTC_String
               | N_Date_To_Locale_String | N_Date_To_Locale_Date_String | N_Date_To_Locale_Time_String =>
               if Is_NaN (T) then
                  R := Str_Val ("Invalid Date");
                  return;
               end if;
               declare
                  L : constant Parts := Split (Local_Time (T));
                  U : constant Parts := Split (T);
               begin
                  case Id is
                     when N_Date_To_String => R := Str_Val (Date_Part (L) & " " & Time_Part (T, L));
                     when N_Date_To_Date_String => R := Str_Val (Date_Part (L));
                     when N_Date_To_Time_String => R := Str_Val (Time_Part (T, L));
                     when N_Date_To_UTC_String =>
                        R := Str_Val (Day_Names (Natural (U.WD)) & ", " & Pad (U.D, 2) & " "
                                      & Month_Names (Natural (U.Mo)) & " " & Year_Text (U.Y) & " " & Pad (U.H, 2)
                                      & ":" & Pad (U.Mi, 2) & ":" & Pad (U.S, 2) & " GMT");
                     when N_Date_To_Locale_String => R := Str_Val (Locale_Date (L) & ", " & Locale_Time (L));
                     when N_Date_To_Locale_Date_String => R := Str_Val (Locale_Date (L));
                     when others => R := Str_Val (Locale_Time (L));
                  end case;
               end;
            when N_Date_Get_Full_Year .. N_Date_Get_UTC_Milliseconds | N_Date_Get_Year =>
               if Is_NaN (T) then
                  R := Num (NaN);
                  return;
               end if;
               declare
                  P : constant Parts :=
                    Split ((if Id in N_Date_Get_UTC_Full_Year .. N_Date_Get_UTC_Milliseconds then T
                            else Local_Time (T)));
               begin
                  R := Int_Value
                    ((case Id is
                        when N_Date_Get_Full_Year | N_Date_Get_UTC_Full_Year => P.Y,
                        when N_Date_Get_Year => P.Y - 1900,
                        when N_Date_Get_Month | N_Date_Get_UTC_Month => P.Mo - 1,
                        when N_Date_Get_Date | N_Date_Get_UTC_Date => P.D,
                        when N_Date_Get_Day | N_Date_Get_UTC_Day => P.WD,
                        when N_Date_Get_Hours | N_Date_Get_UTC_Hours => P.H,
                        when N_Date_Get_Minutes | N_Date_Get_UTC_Minutes => P.Mi,
                        when N_Date_Get_Seconds | N_Date_Get_UTC_Seconds => P.S,
                        when others => P.Ms));
               end;
            when N_Date_Set_Full_Year .. N_Date_Set_UTC_Milliseconds =>
               declare
                  UTC : constant Boolean := Id in N_Date_Set_UTC_Full_Year .. N_Date_Set_UTC_Milliseconds;
                  Base_T : constant Long_Float :=
                    (if Is_NaN (T) then (if Id in N_Date_Set_Full_Year | N_Date_Set_UTC_Full_Year then 0.0 else NaN)
                     elsif UTC then T else Local_Time (T));
                  P : Parts;
                  Y, Mo, D, Hh, Mi, S, Ms : Long_Float;
                  function A (K : Positive; Default : Long_Long_Integer) return Long_Float is
                    (if K <= Argc then Arg_Number (K) else Long_Float (Default));
               begin
                  if Is_NaN (Base_T) then
                     for K in 1 .. Argc loop
                        Y := Arg_Number (K);
                     end loop;
                     R := Num (NaN);
                     return;
                  end if;
                  P := Split (Base_T);
                  Y := Long_Float (P.Y);
                  Mo := Long_Float (P.Mo - 1);
                  D := Long_Float (P.D);
                  Hh := Long_Float (P.H);
                  Mi := Long_Float (P.Mi);
                  S := Long_Float (P.S);
                  Ms := Long_Float (P.Ms);
                  case Id is
                     when N_Date_Set_Full_Year | N_Date_Set_UTC_Full_Year =>
                        Y := A (1, 0);
                        Mo := A (2, P.Mo - 1);
                        D := A (3, P.D);
                     when N_Date_Set_Month | N_Date_Set_UTC_Month =>
                        Mo := A (1, 0);
                        D := A (2, P.D);
                     when N_Date_Set_Date | N_Date_Set_UTC_Date =>
                        D := A (1, 0);
                     when N_Date_Set_Hours | N_Date_Set_UTC_Hours =>
                        Hh := A (1, 0);
                        Mi := A (2, P.Mi);
                        S := A (3, P.S);
                        Ms := A (4, P.Ms);
                     when N_Date_Set_Minutes | N_Date_Set_UTC_Minutes =>
                        Mi := A (1, 0);
                        S := A (2, P.S);
                        Ms := A (3, P.Ms);
                     when N_Date_Set_Seconds | N_Date_Set_UTC_Seconds =>
                        S := A (1, 0);
                        Ms := A (2, P.Ms);
                     when others =>
                        Ms := A (1, 0);
                  end case;
                  if Argc = 0 then
                     Store (NaN);
                     return;
                  end if;
                  declare
                     New_T : constant Long_Float := Make (Y, Mo, D, Hh, Mi, S, Ms);
                  begin
                     Store ((if UTC then New_T else UTC_Of (New_T)));
                  end;
               end;
            when others =>
               null;
         end case;
   end case;
end Date_Native;
