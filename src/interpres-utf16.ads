--  UTF-16, as ECMAScript strings hold text: code units, and a code point
--  above FFFF as a surrogate pair (ECMA-262 11.1.1, UTF16EncodeCodePoint).
with Interpres.UTF8; use Interpres.UTF8;

package Interpres.UTF16 with SPARK_Mode, Pure is

   type Code_Unit is mod 2**16;
   type Unit_Array is array (Positive range <>) of Code_Unit;

   --  UTF16EncodeCodePoint (cp): one unit, or two, as the specification
   --  computes them.
   function Units_Of (C : Code_Point) return Positive is (if C <= 16#FFFF# then 1 else 2);

   function Unit_Of (C : Code_Point; K : Positive) return Code_Unit is
     (if C <= 16#FFFF# then Code_Unit (C)
      elsif K = 1 then Code_Unit ((C - 16#1_0000#) / 16#400# + 16#D800#)
      else Code_Unit ((C - 16#1_0000#) mod 16#400# + 16#DC00#))
   with Pre => K <= Units_Of (C);

   --  CodePointAt's reading of a pair: a lead then a trail make one code
   --  point, which encodes back to them.
   function Is_Lead (U : Code_Unit) return Boolean is (U in 16#D800# .. 16#DBFF#);
   function Is_Trail (U : Code_Unit) return Boolean is (U in 16#DC00# .. 16#DFFF#);

   function Pair_Value (Lead, Trail : Code_Unit) return Code_Point is
     (Natural (Lead - 16#D800#) * 16#400# + Natural (Trail - 16#DC00#) + 16#1_0000#)
   with Pre  => Is_Lead (Lead) and then Is_Trail (Trail),
        Post => Pair_Value'Result in 16#1_0000# .. 16#10_FFFF#
                and then Unit_Of (Pair_Value'Result, 1) = Lead and then Unit_Of (Pair_Value'Result, 2) = Trail;

   --  Append C's units to U at Count (U (1 .. Count) so far).
   procedure Append (U : in out Unit_Array; Count : in out Natural; C : Code_Point)
   with Pre  => U'First = 1 and then Units_Of (C) <= U'Last and then Count <= U'Last - Units_Of (C),
        Post => Count = Count'Old + Units_Of (C)
                and then U (1 .. Count'Old) = U'Old (1 .. Count'Old)
                and then (for all K in 1 .. Units_Of (C) => U (Count'Old + K) = Unit_Of (C, K));

end Interpres.UTF16;
