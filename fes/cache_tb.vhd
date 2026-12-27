-- SPDX-License-Identifier: GPL-3.0-or-later
-- Exercise the Game Pak cache with the memory mux's single-pulse request.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity cache_tb is end;

architecture test of cache_tb is
   constant lines : positive := 1024;
   constant base : natural := 16#100000#;
   signal clk, power, request, ready : std_logic := '0';
   signal addr : std_logic_vector(23 downto 0) := (others => '0');
   signal first, second, data : std_logic_vector(31 downto 0);
   signal line : std_logic_vector(63 downto 0);
   signal hit, fetch : std_logic;
   signal target : std_logic_vector(24 downto 0);

   function word(a : natural) return std_logic_vector is
   begin
      return x"A5" & std_logic_vector(to_unsigned(a, 24));
   end;
begin
   dut: entity work.cache
      generic map(lines, 24, 32, base)
      port map(clk, power, request, addr, data, hit, line,
               fetch, ready, target, first, second);

   process
      procedure tick(h, f : std_logic := '0') is
      begin
         wait for 5 ns;
         clk <= '1';
         wait for 5 ns;
         clk <= '0';
         assert hit = h and fetch = f report "unexpected cache response" severity failure;
      end;

      procedure access_word(a : natural; cached : boolean; early : natural := 0) is
         constant low : natural := a - (a mod 2);
      begin
         addr <= std_logic_vector(to_unsigned(a, addr'length));
         if early /= 0 then
            -- One request during invalidation, including its drain cycle.
            for i in 1 to lines + 1 loop
               if i = early then request <= '1'; else request <= '0'; end if;
               tick;
            end loop;
            request <= '0';
         else
            request <= '1';
         end if;
         if cached then
            tick('1', '0');
            assert data = word(a) and line = word(low+1) & word(low)
               report "wrong data or line order" severity failure;
            request <= '0';
            tick;
         else
            tick;
            request <= '0';
            tick('0', '1');
            assert unsigned(target) = base + a report "miss address" severity failure;
            for i in 1 to a mod 5 loop tick; end loop;
            first <= word(a);
            ready <= '1';
            tick;
            second <= word(low + 1 - (a mod 2));
            ready <= '0';
            tick;
            tick; -- commit both the data and the tag
         end if;
      end;

      procedure restart is
      begin
         power <= '0';
         tick;
         power <= '1';
      end;
   begin
      restart;
      access_word(0, false, 1);
      access_word(1, true);
      for i in 1 to lines - 1 loop
         access_word(2*i + i mod 2, false);
         access_word(2*i + 1 - i mod 2, true);
      end loop;
      for i in 0 to lines - 1 loop
         access_word(2*i, true);
         access_word(2*i+1, true);
      end loop;
      access_word(16#ffffff#, false);
      access_word(16#fffffe#, true);
      access_word(2*lines - 1, false);
      restart;
      access_word(2*lines - 1, false, lines + 1);
      for i in 0 to lines - 2 loop
         access_word(2*i, false);
      end loop;
      restart;
      for i in 1 to lines/2 loop tick; end loop;
      restart;
      access_word(0, false, lines);
      access_word(1, true);
      -- Even the all-ones address tag must miss on an invalid line.
      restart;
      access_word(16#ffffff#, false, lines + 1);
      access_word(16#fffffe#, true);
      -- Power can drop between the two data beats of a miss.
      addr <= x"003123";
      request <= '1';
      tick;
      request <= '0';
      tick('0', '1');
      ready <= '1';
      tick;
      ready <= '0';
      restart;
      access_word(16#3123#, false, 1);
      access_word(16#3122#, true);
      report "PASS cache fills, hits, aliases, invalidation and early requests";
      wait;
   end process;
end;
