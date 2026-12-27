library IEEE;
use IEEE.std_logic_1164.all;  
use IEEE.numeric_std.all;     

use work.pProc_bus_gba.all;
use work.pReg_gba_serial.all;

entity gba_serial is
   port 
   (
      clk100            : in    std_logic;  
      gb_bus            : inout proc_bus_gb_type := ((others => 'Z'), (others => 'Z'), (others => 'Z'), 'Z', 'Z', 'Z', "ZZ", "ZZZZ", 'Z');
      
      -- FES: the two machines share a clock, not a CPU instruction stream.
      tick              : in  std_logic;
      linked            : in  std_logic;
      child             : in  std_logic;
      peer              : in  std_logic_vector(21 downto 0);
      cable             : out std_logic_vector(21 downto 0);
      IRP_Serial        : out std_logic := '0'
   );
end entity;

architecture arch of gba_serial is

   -- FES: 120h and 12Ah are aliases, each with a single read driver.
   signal control, control_read, send_word, send_read, rcnt_read : std_logic_vector(15 downto 0);
   signal data_write, data_read : std_logic_vector(31 downto 0);
   signal control_we, send_we, data_we : std_logic;
   signal control_lanes, send_lanes, data_lanes : std_logic_vector(3 downto 0);
   signal REG_RCNT        : std_logic_vector(RCNT       .upper downto RCNT       .lower) := (others => '0');
   signal REG_IR          : std_logic_vector(IR         .upper downto IR         .lower) := (others => '0');
   signal REG_JOYCNT      : std_logic_vector(JOYCNT     .upper downto JOYCNT     .lower) := (others => '0');
   signal REG_JOY_RECV    : std_logic_vector(JOY_RECV   .upper downto JOY_RECV   .lower) := (others => '0');
   signal REG_JOY_TRANS   : std_logic_vector(JOY_TRANS  .upper downto JOY_TRANS  .lower) := (others => '0');
   signal REG_JOYSTAT     : std_logic_vector(JOYSTAT    .upper downto JOYSTAT    .lower) := (others => '0');

   signal busy, transfer_error, multi, normal, ready, start, multi_start : std_logic := '0';
   signal clk_out, sc, prev_sc, so, si, prev_si : std_logic := '1';
   signal clock_count : natural range 0 to 31 := 0;
   signal bits_left : natural range 0 to 32 := 0;
   signal remaining : natural range 0 to 65535 := 0;
   signal data : std_logic_vector(31 downto 0) := (others => '0');
   signal octet : std_logic_vector(7 downto 0) := (others => '0');
   signal incoming : std_logic_vector(31 downto 0) := (others => '1');

   -- GBA cycles including the inter-player gap and timeout for the empty
   -- sockets. Timing reference: mGBA src/gba/sio.c, GBASIOCyclesPerTransfer.
   function duration(baud : std_logic_vector(1 downto 0); paired : std_logic) return natural is
   begin
      case baud is
         when "00" => if paired = '1' then return 63427; else return 31976; end if;
         when "01" => if paired = '1' then return 16241; else return 8378; end if;
         when "10" => if paired = '1' then return 10998; else return 5750; end if;
         when others => if paired = '1' then return 5755; else return 3140; end if;
      end case;
   end function;
begin
   iSIODATA32 : entity work.eProcReg_gba generic map (SIODATA32)
      port map (clk100, gb_bus, data_read, data_write, data_we, data_lanes);
   iSIOMULTI2 : entity work.eProcReg_gba generic map (SIOMULTI2)
      port map (clk100, gb_bus, x"FFFF", open);
   iSIOMULTI3 : entity work.eProcReg_gba generic map (SIOMULTI3)
      port map (clk100, gb_bus, x"FFFF", open);
   iSIOCNT : entity work.eProcReg_gba generic map (SIOCNT)
      port map (clk100, gb_bus, control_read, control, control_we, control_lanes);
   iSIODATA8 : entity work.eProcReg_gba generic map (SIODATA8)
      port map (clk100, gb_bus, send_read, send_word, send_we, send_lanes);
   iRCNT : entity work.eProcReg_gba generic map (RCNT)
      port map (clk100, gb_bus, rcnt_read, REG_RCNT);
   iIR          : entity work.eProcReg_gba generic map (IR         ) port map  (clk100, gb_bus, REG_IR         , REG_IR         );  
   iJOYCNT      : entity work.eProcReg_gba generic map (JOYCNT     ) port map  (clk100, gb_bus, REG_JOYCNT     , REG_JOYCNT     );  
   iJOY_RECV    : entity work.eProcReg_gba generic map (JOY_RECV   ) port map  (clk100, gb_bus, REG_JOY_RECV   , REG_JOY_RECV   );  
   iJOY_TRANS   : entity work.eProcReg_gba generic map (JOY_TRANS  ) port map  (clk100, gb_bus, REG_JOY_TRANS  , REG_JOY_TRANS  );  
   iJOYSTAT     : entity work.eProcReg_gba generic map (JOYSTAT    ) port map  (clk100, gb_bus, REG_JOYSTAT    , REG_JOYSTAT    );  
   
   -- FES: a local two-ended link. Bits 21:20 carry the parent's baud,
   -- 19 starts both ends together, 18 reports multiplayer mode, 17:16
   -- are normal SC and SO. The low word is sampled only at launch.
   multi <= '1' when REG_RCNT(15) = '0' and control(13 downto 12) = "10" else '0';
   normal <= not REG_RCNT(15) and not control(13);
   start <= control_we and control_lanes(0) and control(7);
   multi_start <= start and multi and not child and not busy;
   ready <= multi and linked and peer(18);
   cable <= control(1 downto 0) & multi_start & multi & clk_out & so & send_word;

   sc <= clk_out when control(0) = '1' else peer(17) or not linked;
   si <= peer(16) or not linked;
   so <= control(3) when busy = '0' or normal = '0' else
         '0' when control(0) = '0' and sc = '1' else
         data(31) when control(12) = '1' else octet(7);

   data_read <= data;
   send_read <= x"00" & octet when normal = '1' else send_word;
   control_read <= '0' & control(14 downto 8) & busy & transfer_error & '0' &
                   child & ready & child & control(1 downto 0) when multi = '1' else
                   '0' & control(14 downto 8) & busy & control(6 downto 3) & si &
                   control(1 downto 0) when normal = '1' else control;
   rcnt_read <= REG_RCNT(15 downto 4) & '1' & child & ready & not busy when multi = '1' else
                REG_RCNT(15 downto 4) & so & si & '1' & sc when normal = '1' else REG_RCNT;

   process(clk100)
   begin
      if rising_edge(clk100) then
         IRP_Serial <= '0';
         prev_sc <= sc;
         prev_si <= si;

         if gb_bus.rst = '1' then
            busy <= '0';
            transfer_error <= '0';
            clk_out <= '1';
            remaining <= 0;
            data <= (others => '0');
            octet <= (others => '0');
         elsif multi = '1' then
            clk_out <= '1';
            if multi_start = '1' or (child = '1' and ready = '1' and peer(19) = '1') then
               data <= (others => '1');
               busy <= '1';
               transfer_error <= '0';
               if child = '1' then
                  incoming <= send_word & peer(15 downto 0);
                  remaining <= duration(peer(21 downto 20), '1');
               else
                  if ready = '1' then
                     incoming <= peer(15 downto 0) & send_word;
                  else
                     incoming <= x"FFFF" & send_word;
                  end if;
                  remaining <= duration(control(1 downto 0), ready);
               end if;
            elsif remaining = 0 then
               busy <= '0';
            elsif tick = '1' then
               remaining <= remaining - 1;
               if remaining = 1 then
                  busy <= '0';
                  data <= incoming;
                  IRP_Serial <= control(14);
               end if;
            end if;
         else
            remaining <= 0;
            transfer_error <= '0';
            if data_we = '1' then
               for i in 0 to 3 loop
                  if data_lanes(i) = '1' then
                     data(i*8+7 downto i*8) <= data_write(i*8+7 downto i*8);
                  end if;
               end loop;
            end if;
            if send_we = '1' and send_lanes(2) = '1' then
               octet <= send_word(7 downto 0);
            end if;
            if normal = '0' or remaining /= 0 then
               busy <= '0';
               clk_out <= '1';
            elsif control_we = '1' and control_lanes(0) = '1' then
               busy <= control(7);
               clk_out <= '1';
               clock_count <= 0;
               if control(12) = '1' then bits_left <= 32; else bits_left <= 8; end if;
            elsif busy = '1' then
               -- Normal mode. One end supplies SC. Both shift on its rising edge.
               if tick = '1' and control(0) = '1' then
                  if clock_count = 31 or (control(1) = '1' and clock_count = 3) then
                     clk_out <= not clk_out;
                     clock_count <= 0;
                  else
                     clock_count <= clock_count + 1;
                  end if;
               end if;
               if prev_sc = '0' and sc = '1' then
                  if control(12) = '1' then
                     data <= data(30 downto 0) & prev_si;
                  else
                     octet <= octet(6 downto 0) & prev_si;
                  end if;
                  if bits_left = 1 then
                     busy <= '0';
                     IRP_Serial <= control(14);
                  else
                     bits_left <= bits_left - 1;
                  end if;
               end if;
            end if;
         end if;
      end if;
   end process;
end architecture;
