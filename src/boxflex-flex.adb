package body Boxflex.Flex with SPARK_Mode is

   --  Sums over many items can exceed Coord. Accumulate in units of
   --  Coord'Small in a wide integer instead.
   type Units is range -2 ** 62 .. 2 ** 62 - 1;

   Length_Unit : constant Length := Length'Small;
   Coord_Unit : constant Coord := Coord'Small;
   Ratio_Unit : constant Ratio := Ratio'Small;
   --  One step of each fixed-point type, used to convert to and from Units.

   function To_Units (L : Length) return Units is
     (Units (L / Length_Unit));

   function Grow_Units (R : Ratio) return Units is
      (Units (R / Ratio_Unit));
   --  A Ratio as a whole number of its 1/1024 steps (1.0 is 1024).

   function To_Length (U : Units) return Length is
     (Length_Unit * Integer (U))
       with Pre => U >= 0 and then U <= To_Units (Length'Last);
   --  Units back to a Length. The caller guarantees it fits.

   function Clamp (V, Lo, Hi : Length) return Length is
      (if V < Lo or else Hi < Lo then Lo elsif V > Hi then Hi else V);
   --  Min wins over max when they conflict (Hi < Lo), as in CSS.

   -----------------------
   -- Hypothetical_Main --
   -----------------------

   function Hypothetical_Main (I : Item) return Length is
     (Clamp ((if I.Basis_Definite then I.Basis else I.Content_Main),
             I.Min_Main, I.Max_Main));

   ----------------
   -- Form_Lines --
   ----------------

   procedure Form_Lines
     (C     : Container;
      Items : Item_Array;
      Lines : out Line_Array;
      Count : out Natural)
   is
      Limit : constant Units := To_Units (C.Main);
      Gap   : constant Units := To_Units (C.Main_Gap);
      Used  : Units := 0;
      Outer : Units;
   begin
      Lines := [others => (First => 0, Last => 0)];
      Count := 0;

      for K in Items'Range loop
         pragma Loop_Invariant (Count <= K - Items'First);
         pragma Loop_Invariant (Count = 0 or else Lines (Count).Last = K - 1);
         pragma Loop_Invariant (Used in 0 .. Units (K - Items'First) * 4 * 2 ** 30);
         pragma Loop_Invariant (if C.Wrap = No_Wrap then Count <= 1);
         pragma Loop_Invariant
           (for all M in 1 .. Count =>
              Lines (M).First in Items'First .. K - 1
              and then Lines (M).Last in Lines (M).First .. K - 1);

         Outer := To_Units (Items (K).Margin_Main_Start)
                  + To_Units (Hypothetical_Main (Items (K)))
                  + To_Units (Items (K).Margin_Main_End);

         if Count = 0
           or else (C.Wrap /= No_Wrap and then Used + Gap + Outer > Limit)
         then
            --  Open a new line. A line always takes at least one item.
            Count := Count + 1;
            Lines (Count) := (First => K, Last => K);
            Used := Outer;
         else
            Lines (Count).Last := K;
            Used := Used + Gap + Outer;
         end if;
      end loop;
   end Form_Lines;

   ---------------------
   -- Distribute_Grow --
   ---------------------

   procedure Distribute_Grow (C : Container; Items : in out Item_Array) is
      Max_U : constant Units := To_Units (Length'Last); --  2**30
      Step_Max : constant Units := 4 * Max_U; --  most one item adds to used
      Used : Units := 0;
      Total_Grow : Units := 0;
      Free : Units;
      Given : Units := 0;
      Share : Units;
   begin
      --  1. How much of the line is already taken, and how much grow is there?
      for K in Items'Range loop
         pragma Loop_Invariant (Used in 0 .. Units (K - Items'First) * Step_Max);
         pragma Loop_Invariant
            (Total_Grow in 0 .. Units (K - Items'First) * Grow_Units (Ratio'Last));
         Used := Used + To_Units (Items (K).Margin_Main_Start)
                        + To_Units (Items (K).Main)
                        + To_Units (Items (K).Margin_Main_End);
         if K > Items'First then
            Used := Used + To_Units (C.Main_Gap);
         end if;
         Total_Grow := Total_Grow + Grow_Units (Items (K).Grow);
      end loop;
      Free := To_Units (C.Main) - Used;
      --  Nothing to share, or nobody wants it.
      if Free <= 0 or else Total_Grow = 0 then
         return;
      end if;
      --  2. Each item gets Free * Grow / Total_Grow (integer division
      --     rounds down, so a few units may be left over).
      for K in Items'Range loop
         pragma Loop_Invariant (Given in 0 .. Free);
         pragma Loop_Invariant
            (for all J in Items'Range =>
               Inputs_Unchanged (Items'Loop_Entry (J), Items (J))
               and then Items (J).Main >= Items'Loop_Entry (J).Main);
         pragma Assert (Free in 1 .. 2 ** 30 and then Total_Grow >= 1);
         Share := Free * Grow_Units (Items (K).Grow) / Total_Grow;
         --  Never more than what is left, nor more than a Length holds.
         --  Neither cap changes the result for a real line.
         Share := Units'Min (Share, Free - Given);
         Share := Units'Min (Share, Max_U - To_Units (Items (K).Main));
         Items (K).Main := To_Length (To_Units (Items (K).Main) + Share);
         Given := Given + Share;
      end loop;
      --  3. Hand out the leftover units one at a time, first growing item
      --    first, until the line is filled exactly.
      for K in Items'Range loop
         pragma Loop_Invariant (Given in 0 .. Free);
         pragma Loop_Invariant
            (for all J in Items'Range =>
               Inputs_Unchanged (Items'Loop_Entry (J), Items (J))
               and then Items (J).Main >= Items'Loop_Entry (J).Main);
         exit when Given = Free;
         if Items (K).Grow > 0.0 and then Items (K).Main < Length'Last then
            Items (K).Main := To_Length (To_Units (Items (K).Main) + 1);
            Given := Given + 1;
         end if;
      end loop;
   end Distribute_Grow;

   -------------------
   -- Cross helpers --
   -------------------

   --  The item's own Self wins; Auto means "use the container's Align"
   function Effective_Align (C : Container; I : Item) return Align_Self is
      (if I.Self /= Auto then I.Self
       else (case C.Align is
               when Stretch => Stretch,
               when Flex_Start   => Flex_Start,
               when Flex_End     => Flex_End,
               when Center  => Center,
               when Baseline => Baseline));

   function Room (C : Container; I : Item) return Units is
      (To_Units (C.Cross) - To_Units (I.Margin_Cross_Start)
                          - To_Units (I.Margin_Cross_End));
   --  Cross space left for the item once its cross margins are taken
   --  Can be negative if the margins are bigger than the container.

   function Free_Cross (C : Container; I : Item) return Units is
      (Room (C, I) - To_Units (I.Cross));
   --  Room the item does not use. Negative if the item is too big.

   function Cross_Offset (C : Container; I : Item) return Units is
      (if Free_Cross (C, I) <= 0 then 0 --  too big: pin to the start for now
       else (case Effective_Align (C, I) is
               when Center     => Free_Cross (C, I) / 2,
               when Flex_End   => Free_Cross (C, I),
               when Auto | Stretch | Flex_Start | Baseline   => 0)) --  TODO: baseline alignment
      with Post => Cross_Offset'Result in 0 .. 2 ** 30;
   --  How far past the Margin_Cross_Start the item sits on the cross axis.
   --  Baseline is out of scope for v1 (ARCHITECTURE.md), so it acts
   --  like Flex_Start for now.

   -------------
   -- Justify --
   -------------

   function Main_Free (C : Container; Items : Item_Array) return Units
     with Pre  => Items'Length <= Max_Nodes,
          Post => Main_Free'Result in -(2 ** 40) .. 2 ** 30;
   --  Main-axis space the line does not use, after grow. Negative when
   --  the items overflow the container.

   function Main_Free (C : Container; Items : Item_Array) return Units is
      Used : Units := 0;
   begin
      for K in Items'Range loop
         pragma Loop_Invariant (Used in 0 .. Units (K - Items'First) * 4 * 2 ** 30);
         Used := Used + To_Units (Items (K).Margin_Main_Start)
                      + To_Units (Items (K).Main)
                      + To_Units (Items (K).Margin_Main_End);
         if K > Items'First then
            Used := Used + To_Units (C.Main_Gap);
         end if;
      end loop;
      return To_Units (C.Main) - Used;
   end Main_Free;

   -----------------------
   -- Distribute_Shrink --
   -----------------------

   procedure Distribute_Shrink (C : Container; Items : in out Item_Array) is
      Limit  : constant Units := 2 ** 22;
      --  Weights are scaled below this, so Need * weight fits in Units.
      Frozen : array (Items'Range) of Boolean;
      Free, Need, Total, Scale, Cut, Given : Units;
      W, D : Units;
      Violated : Boolean;

      function Weight (I : Item) return Units is
        (Grow_Units (I.Shrink) * To_Units (I.Main))
        with Post => Weight'Result in 0 .. 2 ** 50;
      --  Scaled shrink factor: Shrink times the item's size (CSS 9.7).

      function Main_Units (I : Item) return Units is (To_Units (I.Main))
        with Post => Main_Units'Result in 0 .. 2 ** 30
                     and then Main_Units'Result <= To_Units (Length'Last);
      --  The item's size in steps, with its bound stated for the prover.
   begin
      --  Items that cannot shrink are frozen from the start.
      for K in Items'Range loop
         Frozen (K) := Items (K).Shrink = 0.0
                       or else Items (K).Main <= Items (K).Min_Main;
      end loop;

      --  Each round either finishes or freezes at least one more item,
      --  so Items'Length rounds are always enough.
      for Round in Items'Range loop
         pragma Loop_Invariant
           (for all J in Items'Range =>
              Inputs_Unchanged (Items'Loop_Entry (J), Items (J)));
         Free := Main_Free (C, Items);
         exit when Free >= 0;
         Need := -Free;

         Total := 0;
         for K in Items'Range loop
            pragma Loop_Invariant (Total in 0 .. Units (K - Items'First) * 2 ** 50);
            if not Frozen (K) then
               Total := Total + Weight (Items (K));
            end if;
         end loop;
         exit when Total = 0;

         Scale := 1;
         while Total / Scale >= Limit and then Scale < 2 ** 40 loop
            pragma Loop_Invariant (Scale in 1 .. 2 ** 40 - 1);
            Scale := Scale * 2;
         end loop;

         --  Would any item go below its minimum? Freeze those at the min.
         Violated := False;
         for K in Items'Range loop
            pragma Loop_Invariant
              (for all J in Items'Range =>
                 Inputs_Unchanged (Items'Loop_Entry (J), Items (J)));
            if not Frozen (K) then
               W   := Units'Min (Weight (Items (K)) / Scale, Limit - 1);
               D   := Units'Max (Total / Scale, 1);
               Cut := Need * W / D;
               if To_Units (Items (K).Main) - Cut < To_Units (Items (K).Min_Main) then
                  Items (K).Main := Items (K).Min_Main;
                  Frozen (K) := True;
                  Violated := True;
               end if;
            end if;
         end loop;

         if not Violated then
            Given := 0;
            for K in Items'Range loop
               pragma Loop_Invariant (Given in 0 .. Units (K - Items'First) * 2 ** 30);
               pragma Loop_Invariant
                 (for all J in Items'Range =>
                    Inputs_Unchanged (Items'Loop_Entry (J), Items (J)));
               if not Frozen (K) then
                  W   := Units'Min (Weight (Items (K)) / Scale, Limit - 1);
                  D   := Units'Max (Total / Scale, 1);
                  pragma Assert (Need in 1 .. 2 ** 40 and then W in 0 .. Limit - 1 and then D >= 1);
                  Cut := Need * W / D;
                  Cut := Units'Min (Cut, Main_Units (Items (K)));
                  Items (K).Main := To_Length (Main_Units (Items (K)) - Cut);
                  Given := Given + Cut;
               end if;
            end loop;
            --  Rounding left a few steps: take them one at a time.
            for K in Items'Range loop
               pragma Loop_Invariant
                 (for all J in Items'Range =>
                    Inputs_Unchanged (Items'Loop_Entry (J), Items (J)));
               exit when Given >= Need;
               if not Frozen (K) and then Items (K).Main > Items (K).Min_Main then
                  Items (K).Main := To_Length (To_Units (Items (K).Main) - 1);
                  Given := Given + 1;
               end if;
            end loop;
            exit;
         end if;
      end loop;
   end Distribute_Shrink;

   ------------------
   -- Justify_Line --
   ------------------

   procedure Justify_Line
     (Justify : Justify_Content;
      Free    : Units;
      Count   : Units;
      Lead    : out Units;
      Between : out Units)
     with Pre  => Free <= 2 ** 30 and then Count >= 1,
          Post => Lead in 0 .. 2 ** 30 and then Between in 0 .. 2 ** 30;
   --  Step 5 for one line of Count items with Free space left over.
   --  Lead = space before the first item, Between = extra space added
   --  after each gap. No free space (or overflow) means no extra space.

   procedure Justify_Line
     (Justify : Justify_Content;
      Free    : Units;
      Count   : Units;
      Lead    : out Units;
      Between : out Units) is
   begin
      Lead := 0;
      Between := 0;
      if Free > 0 then
         case Justify is
            when Flex_Start => null;
            when Flex_End => Lead := Free;
            when Center => Lead := Free / 2;
            when Space_Between =>
               if Count > 1 then
                  Between := Free / (Count - 1);
               end if;
            when Space_Around =>
               Between := Free / Count;
               Lead := Between / 2;
            when Space_Evenly =>
               Between := Free / (Count + 1);
               Lead := Between;
         end case;
      end if;
   end Justify_Line;

   ----------------
   -- Line_Cross --
   ----------------

   function Line_Cross (Items : Item_Array) return Length;
   --  Cross size of one wrapped line: its biggest item, margins included.

   function Line_Cross (Items : Item_Array) return Length is
      Max_U   : constant Units := To_Units (Length'Last);
      Biggest : Units := 0;
   begin
      for K in Items'Range loop
         pragma Loop_Invariant (Biggest in 0 .. 3 * Max_U);
         Biggest := Units'Max
           (Biggest, To_Units (Items (K).Margin_Cross_Start)
                     + To_Units (Items (K).Cross)
                     + To_Units (Items (K).Margin_Cross_End));
      end loop;
      return To_Length (Units'Min (Biggest, Max_U));
   end Line_Cross;

   -----------------
   -- Align_Lines --
   -----------------

   procedure Align_Lines
     (Lines   : Align_Content;
      Free    : Units;
      Count   : Units;
      Lead    : out Units;
      Between : out Units;
      Extra   : out Units;
      Rest    : out Units)
     with Pre  => Free <= 2 ** 30 and then Count >= 1,
          Post => Lead in 0 .. 2 ** 30 and then Between in 0 .. 2 ** 30
                  and then Extra in 0 .. 2 ** 30 and then Rest in 0 .. Count - 1;
   --  Step 6 across lines (align-content) for Count wrapped lines with
   --  Free cross space left over. Lead = space before the first line,
   --  Between = extra space after each cross gap, Extra = space added to
   --  every line (Stretch), and the first Rest lines get one more unit,
   --  the same leftover rule as flex-grow. No free space means none of it.

   procedure Align_Lines
     (Lines   : Align_Content;
      Free    : Units;
      Count   : Units;
      Lead    : out Units;
      Between : out Units;
      Extra   : out Units;
      Rest    : out Units) is
   begin
      Lead := 0;
      Between := 0;
      Extra := 0;
      Rest := 0;
      if Free > 0 then
         case Lines is
            when Flex_Start => null;
            when Flex_End => Lead := Free;
            when Center => Lead := Free / 2;
            when Space_Between =>
               if Count > 1 then
                  Between := Free / (Count - 1);
               end if;
            when Space_Around =>
               Between := Free / Count;
               Lead := Between / 2;
            when Stretch =>
               Extra := Free / Count;
               Rest := Free - Extra * Count;
         end case;
      end if;
   end Align_Lines;

   -------------
   -- Resolve --
   -------------

   --  Steps 1 to 7. Step 2 breaks the items into lines; steps 3 to 5
   --  and 7 then run once per line. For a wrap container, step 6 first
   --  shares the container's leftover cross space between the lines
   --  (align-content). Wrap_Reverse is laid out like Wrap here; the
   --  caller mirrors the cross positions (Boxflex.Layout).

   procedure Resolve (C : Container; Items : in out Item_Array) is
      Gap   : constant Units := To_Units (C.Main_Gap);
      Max_U : constant Units := To_Units (Length'Last);
      --   Max_Pos = Coord'Last - Length'Last, and Length'Last = 2**22
      --   so a position below Length'Last (as a Coord) is safe

      Lines      : Line_Array (1 .. Items'Length);
      Count      : Natural;
      Line_Start : Units := 0;
      --  Where the current line starts on the cross axis.
      Line_Gap   : Units := 0;
      Line_Extra : Units := 0;
      Line_Rest  : Units := 0;
      --  align-content results: extra space after each cross gap, extra
      --  cross size for every line, and how many lines get one unit more.

      function Pos (U : Units) return Coord is
         (if U >= Max_U then Max_Pos else Coord_Unit * Integer (U))
         with Pre => U >= 0;
      --   Units to Coord, saturating at Max_Pos.

   begin
   --  Step 1: every item starts at its hypothetical main size, at
   --  position 0 until it is placed.
      for K in Items'Range loop
         pragma Loop_Invariant
           (for all J in Items'Range =>
              Inputs_Unchanged (Items'Loop_Entry (J), Items (J)));
         pragma Loop_Invariant
           (for all J in Items'First .. K - 1 => Placed_In_Range (Items (J)));
         Items (K).Main := Hypothetical_Main (Items (K));
         Items (K).Cross :=
            Clamp (Items (K).Content_Cross, Items (K).Min_Cross, Items (K).Max_Cross);
         Items (K).Pos_Main := 0.0;
         Items (K).Pos_Cross := 0.0;
      end loop;

      --  Step 2: collect the items into lines (one line if No_Wrap).
      Form_Lines (C, Items, Lines, Count);

      --  Step 6, across lines: a wrap container shares its leftover cross
      --  space between the lines (align-content).
      if C.Wrap /= No_Wrap and then Count >= 1 then
         declare
            Used : Units := 0;
            --  Lines plus the cross gaps between them.
         begin
            for N in 1 .. Count loop
               pragma Loop_Invariant (Used in 0 .. Max_U);
               Used := Units'Min
                 (Used + To_Units (Line_Cross (Items (Lines (N).First .. Lines (N).Last)))
                       + (if N > 1 then To_Units (C.Cross_Gap) else 0),
                  Max_U);
            end loop;
            Align_Lines (C.Lines,
                         Free    => To_Units (C.Cross) - Used,
                         Count   => Units (Count),
                         Lead    => Line_Start,
                         Between => Line_Gap,
                         Extra   => Line_Extra,
                         Rest    => Line_Rest);
         end;
      end if;

      for N in 1 .. Count loop
         pragma Loop_Invariant
           (for all J in Items'Range =>
              Inputs_Unchanged (Items'Loop_Entry (J), Items (J))
              and then Placed_In_Range (Items (J)));
         pragma Loop_Invariant (Line_Start in 0 .. Max_U);
         declare
            First   : constant Positive := Lines (N).First;
            Last    : constant Positive := Lines (N).Last;
            LC      : Container := C;
            --  The container as this line sees it. Same as C, except
            --  that a wrapped line's cross size is its own, not C's.
            Cursor  : Units;
            Between : Units;
         begin
            --  Step 3: share this line's free space by Grow, or its
            --  overflow by Shrink.
            Distribute_Grow (C, Items (First .. Last));
            Distribute_Shrink (C, Items (First .. Last));

            --  A wrapped line is as tall as its biggest item, plus its
            --  share of the leftover space when align-content is Stretch.
            if C.Wrap /= No_Wrap then
               LC.Cross := To_Length (Units'Min
                 (To_Units (Line_Cross (Items (First .. Last))) + Line_Extra
                  + (if Units (N) <= Line_Rest then 1 else 0),
                  Max_U));
            end if;

            --  Step 4: Stretch. No declared cross size + Stretch = fill
            --  the line.
            for K in First .. Last loop
               pragma Loop_Invariant
                 (for all J in Items'Range =>
                    Inputs_Unchanged (Items'Loop_Entry (J), Items (J))
                    and then Placed_In_Range (Items (J)));
               if Effective_Align (LC, Items (K)) = Stretch
               and then not Items (K).Cross_Definite
               then
                  declare
                     R : constant Units := Room (LC, Items (K));
                  begin
                     Items (K).Cross :=
                        Clamp ((if R <= 0 then 0.0 else To_Length (R)),
                               Items (K).Min_Cross, Items (K).Max_Cross);
                  end;
               end if;
            end loop;

            --  Step 5: Justify this line.
            Justify_Line (C.Justify,
                          Free    => Main_Free (C, Items (First .. Last)),
                          Count   => Units (Last - First + 1),
                          Lead    => Cursor,
                          Between => Between);

            --  Step 7: place this line's items one after the other along
            --  the main axis, and at Line_Start on the cross axis.
            for K in First .. Last loop
               pragma Loop_Invariant (Cursor in 0 .. Units (K - First + 1) * 5 * 2 ** 30);
               pragma Loop_Invariant
                 (for all J in Items'Range =>
                    Inputs_Unchanged (Items'Loop_Entry (J), Items (J))
                    and then Placed_In_Range (Items (J)));
               Cursor := Cursor + To_Units (Items (K).Margin_Main_Start);
               Items (K).Pos_Main := Pos (Cursor);
               Items (K).Pos_Cross :=
                  Pos (Line_Start + To_Units (Items (K).Margin_Cross_Start)
                       + Cross_Offset (LC, Items (K)));

               Cursor := Cursor + To_Units (Items (K).Main)
                                 + To_Units (Items (K).Margin_Main_End) + Gap + Between;
            end loop;

            --  The next line starts after this one, the cross gap and
            --  any align-content space between lines.
            Line_Start := Units'Min
              (Line_Start + To_Units (LC.Cross) + To_Units (C.Cross_Gap) + Line_Gap,
               Max_U);
         end;
      end loop;
   end Resolve;

end Boxflex.Flex;