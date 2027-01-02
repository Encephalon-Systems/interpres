--  Time zones: the system's TZif files (RFC 8536), version 2 or later,
--  with the POSIX rule of the footer for times past the last transition.
package Interpres.Zones with SPARK_Mode => Off is

   function Floor_Div (A, B : Long_Long_Integer) return Long_Long_Integer is
     (if A >= 0 then A / B else -((-A + B - 1) / B));

   --  Days since 1970-01-01 of a proleptic Gregorian date (month 1 .. 12).
   function Days_From_Civil (Y0 : Long_Long_Integer; M, D : Long_Long_Integer) return Long_Long_Integer;
   procedure Civil_From_Days (Z0 : Long_Long_Integer; Y, M, D : out Long_Long_Integer);

   Max_Trans : constant := 4000;
   type Trans_Array is array (1 .. Max_Trans) of Long_Long_Integer;
   type Index_Array is array (1 .. Max_Trans) of Natural;
   type Zone_Info is record
      Off  : Long_Long_Integer := 0;   --  seconds east of UTC
      Dst  : Boolean := False;
      Abbr : String (1 .. 8) := [others => ' '];
      Len  : Natural := 0;
   end record;
   type Info_Array is array (0 .. 255) of Zone_Info;

   type Rule_Date is record
      M, W, D : Natural := 0;
      Secs    : Long_Long_Integer := 7200;
   end record;

   type Zone_Data is record
      Loaded   : Boolean := False;
      Count    : Natural := 0;
      Times    : Trans_Array;
      Idx      : Index_Array;
      Types    : Info_Array;
      NTypes   : Natural := 0;
      Has_Rule : Boolean := False;
      Std_Off, Dst_Off : Long_Long_Integer := 0;
      Std_Name, Dst_Name : String (1 .. 8) := [others => ' '];
      Std_Len, Dst_Len : Natural := 0;
      Start_R, End_R : Rule_Date;
      Has_Dst  : Boolean := False;
      Valid    : Boolean := False;   --  the file was read
   end record;
   type Zone_Access is access Zone_Data;

   --  The system's local zone (/etc/localtime), read once.
   function Local return Zone_Access;

   --  From now on Local is UTC and no zone is read.
   procedure Stay_In_UTC;

   --  The zone Name ("Europe/London", "UTC"), read once; null when this
   --  system has no such zone (or the name is not a zone's).
   function Named (Name : String) return Zone_Access;

   --  The zone in effect at UTC second S: seconds east of UTC, whether it
   --  is daylight saving time, and its abbreviation. UTC for a null Zone.
   procedure Zone_At (Zone : Zone_Access; S : Long_Long_Integer; Off : out Long_Long_Integer; Dst : out Boolean;
                      Abbr : out String; Len : out Natural);

end Interpres.Zones;
