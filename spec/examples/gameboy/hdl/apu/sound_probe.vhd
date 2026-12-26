-- Read transactions from stdin. Each row selects one register on the CPU
-- bus. A read can inspect another register without advancing the clock.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity sound_probe is
  generic (remove_pops : integer := 0);
end entity;

architecture bench of sound_probe is
  signal clk, rd, wr, pops : std_logic := '0';
  signal ce, reset : std_logic := '1';
  signal addr : std_logic_vector(6 downto 0) := (others => '0');
  signal din, dout : std_logic_vector(7 downto 0) := (others => '0');
  signal lft, rgt : std_logic_vector(15 downto 0);
begin
  pops <= '1' when remove_pops = 1 else '0';
  dut : entity work.gbc_snd port map (
    clk => clk, ce => ce, reset => reset, is_gbc => '1',
    remove_pops => pops,
    s1_read => rd, s1_write => wr, s1_addr => addr,
    s1_readdata => dout, s1_writedata => din, snd_left => lft, snd_right => rgt,
    SaveStateBus_Din => (others => '0'), SaveStateBus_Adr => (others => '0'),
    SaveStateBus_wren => '0', SaveStateBus_rst => reset, SaveStateBus_Dout => open
  );

  process
    variable command, sample : line;
    variable clocks, enable, offset, data : integer;
    procedure tick is
    begin
      wait for 1 ns;
      clk <= '1';
      wait for 1 ns;
      clk <= '0';
      wait for 1 ns;
    end procedure;
  begin
    for i in 1 to 4 loop tick; end loop;
    reset <= '0';
    while not endfile(input) loop
      readline(input, command);
      read(command, clocks);
      read(command, enable);
      read(command, offset);
      read(command, data);
      ce <= '1' when enable = 1 else '0';
      -- The VHDL core takes the low seven address bits rather than the
      -- offset from the first sound register at FF10.
      addr <= std_logic_vector(to_unsigned(16 + offset, addr'length));
      din <= std_logic_vector(to_unsigned(data mod 256, din'length));
      rd <= '1' when data < 0 else '0';
      wr <= '1' when data >= 0 else '0';
      for i in 1 to clocks loop tick; end loop;
      wait for 1 ns;
      assert not is_x(lft & rgt) and (data >= 0 or not is_x(dout)) severity failure;
      write(sample, to_integer(unsigned(dout)));
      write(sample, ' ' & integer'image(to_integer(unsigned(lft))));
      write(sample, ' ' & integer'image(to_integer(unsigned(rgt))));
      writeline(output, sample);
    end loop;
    wait;
  end process;
end architecture;
