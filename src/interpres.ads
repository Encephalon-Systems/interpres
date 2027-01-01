--  Interpres: a JavaScript engine in SPARK. See NOTES.md for the plan.
package Interpres with SPARK_Mode, Pure is

   type Byte is mod 2**8;
   type Byte_Array is array (Positive range <>) of Byte;

   --  The longest source text read.
   Max_Source : constant := 2**30;

end Interpres;
