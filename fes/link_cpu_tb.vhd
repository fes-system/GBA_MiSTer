-- SPDX-License-Identifier: GPL-3.0-or-later
-- Run the diagnostic on both ARM cores. Sample bus requests at the
-- actual external RAM boundaries, in the address map used by GBA.sv.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.link_program.all;

entity link_cpu_tb is
   generic (both_carts : boolean := true);
end;
architecture test of link_cpu_tb is
   type cable_pair is array (0 to 1) of std_logic_vector(21 downto 0);
   type word_pair is array (0 to 1) of std_logic_vector(31 downto 0);
   type pixel_pair is array (0 to 1) of std_logic_vector(17 downto 0);
   constant success : pixel_pair := ("000000111111000000", "000000000000111111"); -- green, blue
   constant roles : std_logic_vector(0 to 1) := "01";
   signal cable : cable_pair;
   function rom(index : natural) return std_logic_vector is
   begin
      if index < code'length then return code(index); end if;
      return x"00000000";
   end function;
   signal pc : word_pair;
   signal done : std_logic_vector(1 downto 0) := "00";
   signal clk, run, wr : std_logic := '0';
   signal addr : std_logic_vector(11 downto 0) := (others => '0');
   signal data : std_logic_vector(31 downto 0) := (others => '0');
begin
   clk <= not clk after 5 ns when done /= "11" else '0';
   process
   begin
      for i in 0 to boot_words - 1 loop
         wait until falling_edge(clk);
         addr <= std_logic_vector(to_unsigned(i, 12));
         data <= code(i);
         wr <= '1';
      end loop;
      wait until falling_edge(clk);
      wr <= '0';
      wait until falling_edge(clk);
      run <= '1';
      wait until done = "11" for 1400 us;
      assert done = "11" report "CPU link timeout at " & to_hstring(pc(0)) &
         " and " & to_hstring(pc(1)) severity failure;
      report "PASS linked ARMs, pads, multiplayer, downloaded code, IRQ and GPU colors, two carts=" & boolean'image(both_carts);
      wait;
   end process;

   sides : for i in 0 to 1 generate
      constant child : std_logic := roles(i);
      constant has_cart : boolean := i = 0 or both_carts;
      constant max_address : std_logic_vector(24 downto 0) :=
         std_logic_vector(to_unsigned(boolean'pos(has_cart) * 128, 25));
      signal rom_addr : std_logic_vector(24 downto 0);
      signal first, second : std_logic_vector(31 downto 0) := (others => '0');
      signal rom_ack : std_logic := '0';
      signal fetched : boolean := false;
      constant base : natural := 9437184 * i;
      signal req, ack, rd, ss_req, ss_ack, rom_req : std_logic := '0';
      signal wdata, irq : std_logic_vector(31 downto 0);
      signal ram_addr : std_logic_vector(25 downto 0);
      signal observed : natural range 0 to 2 := 0;
      signal ran_download : boolean := false;
      signal payload_ok : boolean := false;
      signal pixel : std_logic_vector(17 downto 0);
      signal draw : std_logic;
   begin
      cpu : entity work.gba_top
         generic map (
            Softmap_GBA_Gamerom_ADDR => 196608, Softmap_GBA_WRam_ADDR => base + 131072,
            Softmap_GBA_FLASH_ADDR => base, Softmap_GBA_EEPROM_ADDR => base,
            Softmap_SaveState_ADDR => 58720256, Softmap_Rewind_ADDR => 33554432,
            is_simu => '1', turbosound => 0)
         port map (
            clk100 => clk, GBA_on => run, link_enable => '1', link_child => child,
            link_in => cable(1-i), link_out => cable(i),
            GBA_lockspeed => '1', GBA_cputurbo => '0', GBA_flash_1m => '0',
            CyclePrecalc => x"0064", Underclock => "00", MaxPakAddr => max_address,
            SramFlashEnable => '0', memory_remap => '0', matrix_mapper => '0',
            increaseSSHeaderCount => '0', save_state => '0', load_state => '0',
            pixel_smooth => (others => '0'), interframe_blend => "00", maxpixels => '0',
            shade_mode => "000", hdmode2x_bg => '0', hdmode2x_obj => '0',
            specialmodule => '0', solar_in => "000", tilt => '0', rewind_on => '0',
            rewind_active => '0', savestate_number => 0,
            RTC_timestampNew => '0', RTC_timestampIn => (others => '0'),
            RTC_timestampSaved => (others => '0'), RTC_savedtimeIn => (others => '0'),
            RTC_saveLoaded => '0', cheat_clear => '0', cheats_enabled => '0',
            cheat_on => '0', cheat_in => (others => '0'),
            sdram_read_ena => rom_req, sdram_read_done => rom_ack, sdram_read_addr => rom_addr,
            sdram_read_data => first, sdram_second_dword => second,
            bus_out_Din => wdata, bus_out_Dout => (others => '0'), bus_out_Adr => ram_addr,
            bus_out_rnw => rd, bus_out_ena => req, bus_out_done => ack,
            SAVE_out_Dout => (others => '0'), SAVE_out_ena => ss_req, SAVE_out_done => ss_ack,
            bios_wraddr => addr, bios_wrdata => data, bios_wr => wr,
            KeyA => not child, KeyB => child, KeySelect => '0', KeyStart => '0',
            KeyRight => '0', KeyLeft => '0', KeyUp => '0', KeyDown => '0', KeyR => '0', KeyL => '0',
            AnalogTiltX => (others => '0'), AnalogTiltY => (others => '0'),
            GBA_BusAddr => (others => '0'), GBA_BusRnW => '0', GBA_BusACC => "00",
            GBA_BusWriteData => (others => '0'), GBA_Bus_written => '0',
            largeimg_out_done => '0', largeimg_newframe => '0', largeimg_singlebuf => '0',
            pixel_out_data => pixel, pixel_out_we => draw,
            debug_cpu_pc => pc(i), debug_irq => irq);
      process(clk)
         variable index : natural;
      begin
         if rising_edge(clk) then
            ack <= req;
            ss_ack <= ss_req;
            if run = '1' then
               rom_ack <= rom_req;
               if rom_req = '1' then
                  assert has_cart report "empty cartridge hit the shared ROM" severity failure;
                  index := to_integer(unsigned(rom_addr)) - 196608;
                  assert index < 128 report "ROM access outside test image" severity failure;
                  first <= rom(index);
                  second <= rom(index + 1 - 2 * (index mod 2));
               end if;
               if pc(i)(27) = '1' then fetched <= true; end if;
               if pc(i)(27 downto 24) = x"3" then ran_download <= true; end if;
               if req = '1' then
                  assert fetched = has_cart report "wrong boot path" severity failure;
                  assert rd = '0' and irq(7) = '1' report "write before IRQ" severity failure;
                  if observed = 0 then
                     assert unsigned(ram_addr) = base + 131072 report "EWRAM alias" severity failure;
                     assert wdata = x"5A015A02" report "wrong multiplayer words " & to_hstring(wdata) severity failure;
                     observed <= 1;
                  elsif observed = 1 then
                     assert unsigned(ram_addr) = base + 131073 report "bad status address" severity failure;
                     assert wdata(7 downto 0) = ('0' & '0' & '0' & child & '1' & child & "11")
                        report "wrong link ID or incomplete transfer " & to_hstring(wdata) severity failure;
                     observed <= 2;
                  else
                     assert unsigned(ram_addr) = base + 131074 and wdata = x"5A015A02"
                        report "payload did not write the link result" severity failure;
                     assert ran_download = (i = 1) report "wrong payload source" severity failure;
                     payload_ok <= true;
                  end if;
               end if;
               if payload_ok and draw = '1' and pixel /= (pixel'range => '0') and pixel /= (pixel'range => '1') then
                  assert pixel = success(i) report "wrong pixel CPU " & integer'image(i) &
                     " RGB " & to_hstring(pixel) severity failure;
                  done(i) <= '1';
               end if;
            end if;
         end if;
      end process;
   end generate;
end;
