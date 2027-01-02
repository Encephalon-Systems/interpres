with Ada.Streams.Stream_IO;
with Ada.Directories;

package body Interpres.Zones is

   function Days_From_Civil (Y0 : Long_Long_Integer; M, D : Long_Long_Integer) return Long_Long_Integer is
      Y   : constant Long_Long_Integer := (if M <= 2 then Y0 - 1 else Y0);
      Era : constant Long_Long_Integer := Floor_Div (Y, 400);
      YoE : constant Long_Long_Integer := Y - Era * 400;
      DoY : constant Long_Long_Integer := (153 * (if M > 2 then M - 3 else M + 9) + 2) / 5 + D - 1;
      DoE : constant Long_Long_Integer := YoE * 365 + YoE / 4 - YoE / 100 + DoY;
   begin
      return Era * 146_097 + DoE - 719_468;
   end Days_From_Civil;

   procedure Civil_From_Days (Z0 : Long_Long_Integer; Y, M, D : out Long_Long_Integer) is
      Z   : constant Long_Long_Integer := Z0 + 719_468;
      Era : constant Long_Long_Integer := Floor_Div (Z, 146_097);
      DoE : constant Long_Long_Integer := Z - Era * 146_097;
      YoE : constant Long_Long_Integer := (DoE - DoE / 1460 + DoE / 36_524 - DoE / 146_096) / 365;
      DoY : constant Long_Long_Integer := DoE - (365 * YoE + YoE / 4 - YoE / 100);
      MP  : constant Long_Long_Integer := (5 * DoY + 2) / 153;
   begin
      D := DoY - (153 * MP + 2) / 5 + 1;
      M := (if MP < 10 then MP + 3 else MP - 9);
      Y := YoE + Era * 400 + (if M <= 2 then 1 else 0);
   end Civil_From_Days;


   function Load_Zone (Path : String) return Zone_Access is
      use Ada.Streams.Stream_IO;
      F    : File_Type;
      Zone : constant Zone_Access := new Zone_Data;
   begin
      Zone.Loaded := True;
      Open (F, In_File, Path);
      declare
         N : constant Natural := Natural (Size (F));
         subtype Buf is Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (N));
         B   : Buf;
         Got : Ada.Streams.Stream_Element_Offset;
         P   : Natural;

         function U8 (K : Natural) return Long_Long_Integer is
           (Long_Long_Integer (B (Ada.Streams.Stream_Element_Offset (K))));
         function U32 (K : Natural) return Long_Long_Integer is
           (U8 (K) * 16#100_0000# + U8 (K + 1) * 16#1_0000# + U8 (K + 2) * 16#100# + U8 (K + 3));
         function S32 (K : Natural) return Long_Long_Integer is
           (if U32 (K) >= 16#8000_0000# then U32 (K) - 16#1_0000_0000# else U32 (K));
         function S64 (K : Natural) return Long_Long_Integer is
            Hi : constant Long_Long_Integer := S32 (K);
         begin
            return Hi * 16#1_0000_0000# + U32 (K + 4);
         end S64;

         --  Header at K: counts.
         procedure Counts (K : Natural; IsUT, IsStd, Leap, Time, Typ, Chr : out Natural) is
         begin
            IsUT := Natural (U32 (K + 20));
            IsStd := Natural (U32 (K + 24));
            Leap := Natural (U32 (K + 28));
            Time := Natural (U32 (K + 32));
            Typ := Natural (U32 (K + 36));
            Chr := Natural (U32 (K + 40));
         end Counts;

         UT, Std, Leap, Tim, Typ, Chr : Natural;
      begin
         Read (F, B, Got);
         Close (F);
         if N < 44 or else U8 (1) /= 84 or else U8 (5) < 50 then   --  "TZif", version 2 or later
            return Zone;
         end if;
         Counts (1, UT, Std, Leap, Tim, Typ, Chr);
         P := 45 + Tim * 5 + Typ * 6 + Chr + Leap * 8 + Std + UT;   --  past the v1 block
         Counts (P, UT, Std, Leap, Tim, Typ, Chr);
         P := P + 44;
         if Tim > Max_Trans or else Typ > 256 then
            return Zone;
         end if;
         for K in 1 .. Tim loop
            Zone.Times (K) := S64 (P + (K - 1) * 8);
         end loop;
         P := P + Tim * 8;
         for K in 1 .. Tim loop
            Zone.Idx (K) := Natural (U8 (P + K - 1));
         end loop;
         P := P + Tim;
         declare
            Chars : constant Natural := P + Typ * 6;
         begin
            for K in 0 .. Typ - 1 loop
               declare
                  Z : Zone_Info renames Zone.Types (K);
                  A : Natural := Chars + Natural (U8 (P + K * 6 + 5));
               begin
                  Z.Off := S32 (P + K * 6);
                  Z.Dst := U8 (P + K * 6 + 4) /= 0;
                  Z.Len := 0;
                  while A <= N and then U8 (A) /= 0 and then Z.Len < 8 loop
                     Z.Len := Z.Len + 1;
                     Z.Abbr (Z.Len) := Character'Val (U8 (A));
                     A := A + 1;
                  end loop;
               end;
            end loop;
            P := Chars + Chr + Leap * 12 + Std + UT;
         end;
         Zone.Count := Tim;
         Zone.NTypes := Typ;
         --  The footer: \n TZ string \n.
         if P <= N and then U8 (P) = 10 then
            declare
               S : String (1 .. 80);
               L : Natural := 0;
               K : Natural := P + 1;
               J : Positive := 1;

               procedure Name (Into : out String; Len : out Natural) is
               begin
                  Into := [others => ' '];
                  Len := 0;
                  if J <= L and then S (J) = '<' then
                     J := J + 1;
                     while J <= L and then S (J) /= '>' loop
                        if Len < Into'Length then
                           Len := Len + 1;
                           Into (Len) := S (J);
                        end if;
                        J := J + 1;
                     end loop;
                     J := J + 1;
                  else
                     while J <= L and then S (J) in 'A' .. 'Z' | 'a' .. 'z' loop
                        if Len < Into'Length then
                           Len := Len + 1;
                           Into (Len) := S (J);
                        end if;
                        J := J + 1;
                     end loop;
                  end if;
               end Name;

               function Number return Long_Long_Integer is
                  V : Long_Long_Integer := 0;
               begin
                  while J <= L and then S (J) in '0' .. '9' loop
                     V := V * 10 + Character'Pos (S (J)) - 48;
                     J := J + 1;
                  end loop;
                  return V;
               end Number;

               --  [+-]hh[:mm[:ss]], in seconds.
               function Clock_Time return Long_Long_Integer is
                  Neg : Boolean := False;
                  V   : Long_Long_Integer;
               begin
                  if J <= L and then S (J) in '+' | '-' then
                     Neg := S (J) = '-';
                     J := J + 1;
                  end if;
                  V := Number * 3600;
                  if J <= L and then S (J) = ':' then
                     J := J + 1;
                     V := V + Number * 60;
                     if J <= L and then S (J) = ':' then
                        J := J + 1;
                        V := V + Number;
                     end if;
                  end if;
                  return (if Neg then -V else V);
               end Clock_Time;

               procedure Rule (Rd : out Rule_Date; Ok : out Boolean) is
               begin
                  Ok := False;
                  Rd := (others => <>);
                  if J > L or else S (J) /= 'M' then
                     return;
                  end if;
                  J := J + 1;
                  Rd.M := Natural (Number);
                  J := J + 1;
                  Rd.W := Natural (Number);
                  J := J + 1;
                  Rd.D := Natural (Number);
                  if J <= L and then S (J) = '/' then
                     J := J + 1;
                     Rd.Secs := Clock_Time;
                  end if;
                  Ok := Rd.M in 1 .. 12 and then Rd.W in 1 .. 5 and then Rd.D in 0 .. 6;
               end Rule;

               Ok1, Ok2 : Boolean;
            begin
               while K <= N and then U8 (K) /= 10 and then L < S'Last loop
                  L := L + 1;
                  S (L) := Character'Val (U8 (K));
                  K := K + 1;
               end loop;
               Name (Zone.Std_Name, Zone.Std_Len);
               Zone.Std_Off := -Clock_Time;
               if J <= L and then S (J) /= ',' then
                  Name (Zone.Dst_Name, Zone.Dst_Len);
                  Zone.Dst_Off := Zone.Std_Off + 3600;
                  if J <= L and then S (J) /= ',' then
                     Zone.Dst_Off := -Clock_Time;
                  end if;
                  if J <= L and then S (J) = ',' then
                     J := J + 1;
                     Rule (Zone.Start_R, Ok1);
                     if J <= L and then S (J) = ',' then
                        J := J + 1;
                        Rule (Zone.End_R, Ok2);
                        Zone.Has_Dst := Ok1 and then Ok2;
                     end if;
                  end if;
               end if;
               Zone.Has_Rule := Zone.Std_Len > 0;
            end;
         end if;
      end;
      Zone.Valid := True;
      return Zone;
   exception
      when others =>
         if Is_Open (F) then
            Close (F);
         end if;
         return Zone;
   end Load_Zone;

   --  The UTC second a POSIX rule date falls at, in Year (local Off).
   function Rule_Second (Year : Long_Long_Integer; Rd : Rule_Date; Off : Long_Long_Integer)
     return Long_Long_Integer
   is
      First_Day : constant Long_Long_Integer := Days_From_Civil (Year, Long_Long_Integer (Rd.M), 1);
      WD        : constant Long_Long_Integer := (First_Day + 4) mod 7;
      Dim       : constant Long_Long_Integer :=
        Days_From_Civil ((if Rd.M = 12 then Year + 1 else Year), Long_Long_Integer (Rd.M mod 12 + 1), 1) - First_Day;
      Day       : Long_Long_Integer := 1 + (Long_Long_Integer (Rd.D) - WD + 7) mod 7 + Long_Long_Integer (Rd.W - 1) * 7;
   begin
      while Day > Dim loop
         Day := Day - 7;
      end loop;
      return (First_Day + Day - 1) * 86_400 + Rd.Secs - Off;
   end Rule_Second;

   --  The zone in effect at UTC second S: its offset, and whether DST.
   procedure Zone_At (Zone : Zone_Access; S : Long_Long_Integer; Off : out Long_Long_Integer; Dst : out Boolean;
                      Abbr : out String; Len : out Natural) is
   begin
      Off := 0;
      Dst := False;
      Abbr := [others => ' '];
      Abbr (Abbr'First .. Abbr'First + 2) := "UTC";
      Len := 3;
      if Zone = null then
         return;
      end if;
      if Zone.Has_Rule and then (Zone.Count = 0 or else S >= Zone.Times (Zone.Count)) then
         Off := Zone.Std_Off;
         Abbr := Zone.Std_Name (1 .. Abbr'Length);
         Len := Zone.Std_Len;
         if Zone.Has_Dst then
            declare
               Y, M, D : Long_Long_Integer;
               St, En  : Long_Long_Integer;
            begin
               Civil_From_Days (Floor_Div (S + Zone.Std_Off, 86_400), Y, M, D);
               St := Rule_Second (Y, Zone.Start_R, Zone.Std_Off);
               En := Rule_Second (Y, Zone.End_R, Zone.Dst_Off);
               if (St < En and then S >= St and then S < En) or else (St > En and then (S >= St or else S < En)) then
                  Off := Zone.Dst_Off;
                  Dst := True;
                  Abbr := Zone.Dst_Name (1 .. Abbr'Length);
                  Len := Zone.Dst_Len;
               end if;
            end;
         end if;
         return;
      end if;
      if Zone.NTypes = 0 then
         return;
      end if;
      declare
         T : Natural := 0;
      begin
         if Zone.Count > 0 and then S >= Zone.Times (1) then
            declare
               Lo : Natural := 1;
               Hi : Natural := Zone.Count;
            begin
               while Lo < Hi loop
                  declare
                     Mid : constant Natural := (Lo + Hi + 1) / 2;
                  begin
                     if Zone.Times (Mid) <= S then
                        Lo := Mid;
                     else
                        Hi := Mid - 1;
                     end if;
                  end;
               end loop;
               T := Zone.Idx (Lo);
            end;
         end if;
         Off := Zone.Types (T).Off;
         Dst := Zone.Types (T).Dst;
         Abbr := Zone.Types (T).Abbr (1 .. Abbr'Length);
         Len := Zone.Types (T).Len;
      end;
   end Zone_At;

   Local_Zone : Zone_Access;

   No_Files : Boolean := False;

   procedure Stay_In_UTC is
   begin
      No_Files := True;
   end Stay_In_UTC;

   function Local return Zone_Access is
   begin
      if No_Files then
         return null;
      end if;
      if Local_Zone = null then
         Local_Zone := Load_Zone ("/etc/localtime");
      end if;
      return Local_Zone;
   end Local;

   Max_Named : constant := 64;
   type Name_Access is access String;
   Names : array (1 .. Max_Named) of Name_Access;
   Zones : array (1 .. Max_Named) of Zone_Access;
   Count : Natural := 0;

   function Named (Name : String) return Zone_Access is
      --  A name is letters, digits, and - + _ /, never a path that climbs out.
      function Plain return Boolean is
      begin
         if No_Files or else Name'Length = 0 or else Name'Length > 64 or else Name (Name'First) = '/' then
            return False;
         end if;
         for K in Name'Range loop
            if not (Name (K) in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '+' | '_' | '/')
              or else (Name (K) = '.')
            then
               return False;
            end if;
         end loop;
         return True;
      end Plain;
   begin
      for K in 1 .. Count loop
         if Names (K).all = Name then
            return Zones (K);
         end if;
      end loop;
      if not Plain then
         return null;
      end if;
      declare
         Path : constant String := "/usr/share/zoneinfo/" & Name;
         Z    : Zone_Access := null;
      begin
         if Ada.Directories.Exists (Path)
           and then Ada.Directories."=" (Ada.Directories.Kind (Path), Ada.Directories.Ordinary_File)
         then
            Z := Load_Zone (Path);
            if not Z.Valid then
               Z := null;
            end if;
         end if;
         if Count < Max_Named then
            Count := Count + 1;
            Names (Count) := new String'(Name);
            Zones (Count) := Z;
         end if;
         return Z;
      end;
   end Named;

end Interpres.Zones;
