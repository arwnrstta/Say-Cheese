`timescale 1ns/1ps
module tb; logic clk=0,c=1,u=0,rx=1; logic [10:0] sw=1024+256; wire sl,dl,sr,dr,sv; wire [4:0] led; always #5 clk=~clk;
portrait_draw #(.STEP_PERIOD(60),.PULSE_START(5),.PULSE_LEN(10),.PEN_WAIT(50),.SETTLE(40),.TURN_PERIOD(40),.SLOW_PERIOD(120),.JOG_PERIOD(100),.LINK_DIV(16)) dut(.clk(clk),.btnC(c),.btnU(u),.sw(sw),.link_rx(rx),.stepL(sl),.dirL(dl),.stepR(sr),.dirR(dr),.servo_pwm(sv),.led(led));
int c1=0,c2=0,ns=0,n,v,i,k,fd,starts=0; logic a=0,b=0,bz=0;
always @(posedge clk) begin a<=sl;b<=sr;bz<=led[0]; if(led[0]&~bz) starts++; if(sl&~a) begin c1+=dl?1:-1;ns++;end if(sr&~b) begin c2+=dr?1:-1;ns++;end end
task send(input [7:0] d); begin rx=0;#160; for(i=0;i<8;i++) begin rx=d[i];#160; end rx=1;#160; end endtask
task pk(input [7:0] h,input bad); begin fd=$fopen("packet.txt","r"); k=0; while($fscanf(fd,"%h",v)==1) begin send(k==1?h:(bad&&k==100)?~v[7:0]:v[7:0]); k++; end $fclose(fd); #3000; end endtask
task rep(input string s); $display("%-42s mulai=%0d gambar=%b selesai=%b siap=%b err=%b L=%0d R=%0d langkah=%0d",s,starts,led[0],led[1],led[3],led[4],c1,c2,ns); endtask
initial begin #200 c=0; #500;
 pk("B",0); rep("PB (mode lama): harus diam");
 pk("G",1); rep("PG rusak: harus diam");
 pk("G",0); rep("PG benar: harus mulai sendiri");
 pk("G",0); rep("PG lagi saat menggambar: diabaikan");
 wait(led[1]); #2000 rep("selesai: kembali 0,0");
 ns=0; pk("G",0); rep("orang kedua: mulai sendiri"); wait(led[1]); #2000 rep("selesai lagi");
 u=1;#300 u=0;#2000 rep("btnU masih bisa mengulang");
 c=1;#300 c=0;#500 rep("btnC berhenti"); 
 $finish; end endmodule
