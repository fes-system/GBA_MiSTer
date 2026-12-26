-- SPDX-License-Identifier: GPL-3.0-or-later
-- Exercise the CPU's actual aligned I/O bus, with two independent endpoints.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pProc_bus_gba.all;

entity link_tb is end;
architecture test of link_tb is
   constant idle : proc_bus_gb_type := (
      (others => '0'), (others => 'Z'), (others => '0'), '1', '0', 'Z',
      ACCESS_32BIT, "1111", '0');
   signal clk, tick, stop : std_logic := '0';
   signal linked : std_logic := '1';
   signal a, b : proc_bus_gb_type := idle;
   signal tx, rx : std_logic_vector(21 downto 0);
   signal irq_a, irq_b : std_logic;
begin
   clk <= not clk after 5 ns when stop = '0' else '0';
   parent : entity work.gba_serial port map (clk, a, tick, linked, '0', rx, tx, irq_a);
   child  : entity work.gba_serial port map (clk, b, tick, linked, '1', tx, rx, irq_b);

   process
      variable divider : integer range 0 to 5 := 0;
      procedure step is
      begin
         wait until falling_edge(clk);
         if divider = 5 then
            tick <= '1';
            divider := 0;
         else
            tick <= '0';
            divider := divider + 1;
         end if;
         wait for 0 ns;
      end procedure;
      procedure write_reg(signal portbus : inout proc_bus_gb_type; address : natural;
                          value : std_logic_vector(31 downto 0);
                          lanes : std_logic_vector(3 downto 0) := "1111") is
      begin
         portbus.adr <= std_logic_vector(to_unsigned(address, 28));
         portbus.Din <= value;
         portbus.bEna <= lanes;
         portbus.rnw <= '0';
         portbus.ena <= '1';
         step;
         portbus.ena <= '0';
         portbus.rnw <= '1';
         step;
      end procedure;
      procedure expect(signal portbus : inout proc_bus_gb_type; address : natural;
                       value, mask : std_logic_vector(31 downto 0)) is
      begin
         portbus.adr <= std_logic_vector(to_unsigned(address,28));
         wait for 100 ps;
         assert portbus.done = '1' report "missing register" severity failure;
         assert (portbus.Dout and mask) = value
            report "unexpected read at " & integer'image(address) &
                   " low " & integer'image(to_integer(unsigned(portbus.Dout(15 downto 0)))) &
                   " high " & integer'image(to_integer(unsigned(portbus.Dout(31 downto 16)))) severity failure;
      end procedure;
      procedure complete(cycles : positive; irq : std_logic) is
         variable elapsed : natural := 0;
      begin
         for i in 1 to 6 * (cycles+2) loop
            if tick = '1' then elapsed := elapsed + 1; end if;
            step;
            assert irq_b = irq_a or irq = '0' report "completion IRQ skew" severity failure;
            exit when irq_a = '1';
         end loop;
         assert irq_a = '1' and irq_b = irq report "missing/unexpected serial IRQ" severity failure;
         assert elapsed = cycles report "unexpected duration " & integer'image(elapsed) severity failure;
         step;
         assert irq_a = '0' and irq_b = '0' report "IRQ held more than one clock" severity failure;
      end procedure;
      type durations is array(0 to 3) of positive;
      constant ticks : durations := (63427,16241,10998,5755);
      constant all_bits : std_logic_vector(31 downto 0) := (others => '1');
   begin
      a <= idle;
      b <= idle;
      a.rst <= '1';
      b.rst <= '1';
      step;
      a.rst <= '0';
      b.rst <= '0';
      step;
      for i in 0 to 3 loop
         write_reg(a, 16#128#, x"12346000" or std_logic_vector(to_unsigned(i,32)));
         if i = 0 then expect(a, 16#128#, x"00000000", x"00000008"); end if;
         write_reg(b, 16#128#, x"ABCD6000" or std_logic_vector(to_unsigned(i,32)));
         expect(a, 16#128#, x"00000008", x"0000000C");
         expect(b, 16#128#, x"0000000C", x"0000000C");
         -- A child cannot start a multiplayer exchange.
         write_reg(b, 16#128#, x"00000080" or std_logic_vector(to_unsigned(i,32)), "0001");
         expect(b, 16#128#, x"00000000", x"00000080");
         write_reg(a, 16#128#, x"00000080" or std_logic_vector(to_unsigned(i,32)), "0001");
         expect(a, 16#120#, all_bits, all_bits);
         expect(b, 16#120#, all_bits, all_bits);
         expect(b, 16#128#, x"00000080", x"00000080");
         expect(a, 16#134#, x"00000000", x"00000001");
         complete(ticks(i),'1');
         expect(a, 16#128#, x"00000008", x"000000FC");
         expect(b, 16#128#, x"0000001C", x"000000FC");
         expect(a, 16#120#, x"ABCD1234", all_bits);
         expect(b, 16#120#, x"ABCD1234", all_bits);
         expect(a, 16#124#, all_bits, all_bits);
         expect(b, 16#124#, all_bits, all_bits);
      end loop;

      -- External clock child waits. One aligned 32-bit store sets data and control.
      write_reg(b, 16#128#, x"005A4080");
      for i in 1 to 100 loop step; end loop;
      expect(b, 16#128#, x"00000080", x"00000080");
      write_reg(a, 16#128#, x"00A54083");
      complete(8*8, '1');
      expect(a, 16#128#, x"005A0000", x"00FF0080");
      expect(b, 16#128#, x"00A50000", x"00FF0080");

      write_reg(a, 16#120#, x"87654321");
      write_reg(b, 16#120#, x"DEADBEEF");
      write_reg(a, 16#128#, x"00005080", "0011");
      write_reg(b, 16#128#, x"00005081", "0011");
      complete(32*64, '1');
      expect(a, 16#120#, x"DEADBEEF", all_bits);
      expect(b, 16#120#, x"87654321", all_bits);

      linked <= '0';
      write_reg(a, 16#128#, x"CC116083");
      complete(3140, '0');
      expect(a, 16#120#, x"FFFFCC11", all_bits);
      expect(a, 16#128#, x"00000000", x"00000088");

      -- A cartridge change cancels an outstanding transfer on both ends.
      linked <= '1';
      write_reg(b, 16#128#, x"12346003");
      write_reg(a, 16#128#, x"45676083");
      a.rst <= '1';
      b.rst <= '1';
      step;
      a.rst <= '0';
      b.rst <= '0';
      for i in 1 to 35000 loop
         step;
         assert irq_a = '0' and irq_b = '0' severity failure;
      end loop;
      expect(a, 16#128#, x"00000000", x"00000080");
      report "PASS: four multiplayer rates, normal 8/32, disconnection and reset";
      stop <= '1';
      wait;
   end process;
end architecture;
