# SC2661 UART

The SC2661 is a UART (Universal Asynchronous Receiver/Transmitter) chip

### Read timing of the model

`SC2661_UART.v` answers a read one clock late: its output register is loaded on
the UART clock edge after chip enable and read go active, and the pins show that
register during the strobe. The real SCN2661 drives the data within its access
time, with no clock. Reading the data register clears the data-available flag;
reading the status register does not touch it. The model takes 8 data bits, no
parity, 1 stop bit, whatever is written to its mode register.

### Test program verification

![Screenshot from GTKWave](gtkwave.png)