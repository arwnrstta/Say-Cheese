
// How to use
//   1. Power on (JOG mode). Bring the pen to HOME: sw0/sw1 = move left/right motor,
//      sw2 = direction (up = lengthen), sw3 = pen down.
//   2. Send a picture from the camera board: led3 turns on.
//   3. Turn sw0, sw1, sw3 off and press btnU: the picture is drawn.
//      From Studio (packet starts with 'P' 'G') the drawing starts by itself, without btnU.
//   4. btnU again = draw the same picture again. btnC = stop (the picture is kept).
//   Options: sw4/sw5 = reverse left/right motor, sw6 = reverse servo swing,
//            sw7 = dry run (pen stays up), sw8 = half speed
//            sw10:sw9 = tail correction: 00 off, 01 small, 10 medium, 11 large.
//              Lifting the pen tilts the CD, which drags the tip a few mm down the paper.
//              The servo turns slowly and the motors follow it step by step, so that
//              the tip stays on the same spot.
//              Set it in JOG mode or after a drawing has finished.
//   LEDs: led0 = drawing, led1 = finished, led2 = pen down, led3 = picture ready,
//         led4 = last transfer had an error (send it again)

module portrait_draw #(
    parameter STEP_PERIOD = 333_333,    // clock cycles per step tick (300 steps/s)
    parameter PULSE_START = 100,        // 1 us after DIR settles
    parameter PULSE_LEN   = 1_000,      // 10 us STEP pulse
    parameter PEN_WAIT    = 10_000_000, // 0.1 s rest after the servo has turned
    parameter TURN_PERIOD = 625_000,    // servo turns in 64 parts of this length (0.4 s)
    parameter SLOW_PERIOD = 666_667,    // half speed (150 steps/s)
    parameter JOG_PERIOD  = 1_000_000,  // jog speed (100 steps/s = 2 cm/s)
    parameter LINK_DIV    = 868,        // clock cycles per serial bit (115200 baud)
    parameter SETTLE      = 40_000_000  // 0.4 s for the CD to stop swinging before the pen lands
) (
    input  logic       clk,
    input  logic       btnC,
    input  logic       btnU,
    input  logic [10:0] sw,
    input  logic       link_rx,    // from the camera board
    output logic       stepL,
    output logic       dirL,
    output logic       stepR,
    output logic       dirR,
    output logic       servo_pwm,
    output logic [4:0] led
);
    // ---------------- synchronise inputs ----------------
    wire rst, start_raw;
    wire [10:0] sw_s;
    sync2 s_rst (.clk(clk), .d(btnC),  .q(rst));
    sync2 s_up  (.clk(clk), .d(btnU),  .q(start_raw));
    genvar k;
    generate
        for (k = 0; k < 11; k = k + 1) begin : g_sw
            sync2 s_sw (.clk(clk), .d(sw[k]), .q(sw_s[k]));
        end
    endgenerate

    logic start_d;
    always_ff @(posedge clk) start_d <= start_raw;
    wire auto_go;                               // Studio asked to draw at once
    wire start = (start_raw & ~start_d) | auto_go;   // one pulse per press or per good packet

    // ---------------- picture from the camera board ----------------
    logic [12:0] addr = 0;
    wire  [17:0] word;                          // {pen, x[8:0], y[7:0]}
    wire  [12:0] count;
    wire         ready, link_err;
    logic        busy;                          // drawing: ignore new pictures
    path_receiver #(.DIV(LINK_DIV)) u_rx (
        .clk(clk), .rx(link_rx), .block(busy), .raddr(addr), .rdata(word),
        .count(count), .ready(ready), .err(link_err), .go(auto_go));

    // ---------------- picture point -> belt steps ----------------
    logic               kin_go;
    wire                kin_done;
    wire signed [16:0]  k_t1, k_t2;
    kinematics u_kin (.clk(clk), .go(kin_go), .x(word[16:8]), .y(word[7:0]),
                      .done(kin_done), .t1(k_t1), .t2(k_t2));
    logic               at_end;                 // last move: back to HOME
    wire                pen_want = word[17] & ~at_end & ~sw_s[7];   // sw7 = dry run

    // ---------------- state machine ----------------
    typedef enum logic [3:0] {
        S_JOG, S_FETCH, S_READ, S_KIN, S_DECODE, S_SETTLE, S_TURN, S_PEN, S_AIM, S_SETUP, S_MOVE, S_NEXT, S_DONE
    } state_t;
    state_t state = S_JOG;
    assign busy = (state != S_JOG) && (state != S_DONE);

    logic        [16:0] a1, a2, n, i;    // |delta| for each belt, steps in segment
    logic        pen = 0;
    logic [6:0]  turn = 0;               // servo position: 0 = pen up ... 64 = pen down
    logic [27:0] turn_old = 0;           // the last four positions (the servo lags about 25 ms)
    logic [5:0]  hung = 0;               // how many steps the CD hangs higher right now
    logic [5:0]  hang_want = 0;
    logic [6:0]  part;                   // 64 = all of "lift", 0 = none
    logic [12:0] hang_mul = 0;
    logic [5:0]  lift = 0;               // its size in steps (0.27 mm each)
    logic signed [16:0] tgt1 = 0, tgt2 = 0;   // where this move ends

    // The arm pushes the CD like a crank: share of the tilt = 2 cos(angle) - 1, 0 to 60 degrees
    always_comb case (turn_old[27:21])
        7'd0: part = 7'd64;
        7'd1: part = 7'd64;
        7'd2: part = 7'd64;
        7'd3: part = 7'd64;
        7'd4: part = 7'd64;
        7'd5: part = 7'd64;
        7'd6: part = 7'd63;
        7'd7: part = 7'd63;
        7'd8: part = 7'd63;
        7'd9: part = 7'd63;
        7'd10: part = 7'd62;
        7'd11: part = 7'd62;
        7'd12: part = 7'd62;
        7'd13: part = 7'd61;
        7'd14: part = 7'd61;
        7'd15: part = 7'd60;
        7'd16: part = 7'd60;
        7'd17: part = 7'd59;
        7'd18: part = 7'd58;
        7'd19: part = 7'd58;
        7'd20: part = 7'd57;
        7'd21: part = 7'd57;
        7'd22: part = 7'd56;
        7'd23: part = 7'd55;
        7'd24: part = 7'd54;
        7'd25: part = 7'd53;
        7'd26: part = 7'd53;
        7'd27: part = 7'd52;
        7'd28: part = 7'd51;
        7'd29: part = 7'd50;
        7'd30: part = 7'd49;
        7'd31: part = 7'd48;
        7'd32: part = 7'd47;
        7'd33: part = 7'd46;
        7'd34: part = 7'd45;
        7'd35: part = 7'd44;
        7'd36: part = 7'd42;
        7'd37: part = 7'd41;
        7'd38: part = 7'd40;
        7'd39: part = 7'd39;
        7'd40: part = 7'd38;
        7'd41: part = 7'd36;
        7'd42: part = 7'd35;
        7'd43: part = 7'd34;
        7'd44: part = 7'd32;
        7'd45: part = 7'd31;
        7'd46: part = 7'd29;
        7'd47: part = 7'd28;
        7'd48: part = 7'd27;
        7'd49: part = 7'd25;
        7'd50: part = 7'd23;
        7'd51: part = 7'd22;
        7'd52: part = 7'd20;
        7'd53: part = 7'd19;
        7'd54: part = 7'd17;
        7'd55: part = 7'd16;
        7'd56: part = 7'd14;
        7'd57: part = 7'd12;
        7'd58: part = 7'd11;
        7'd59: part = 7'd9;
        7'd60: part = 7'd7;
        7'd61: part = 7'd5;
        7'd62: part = 7'd4;
        7'd63: part = 7'd2;
        7'd64: part = 7'd0;
        default: part = 7'd0;
    endcase
    always_ff @(posedge clk) begin
        hang_mul  <= part * lift + 13'd32;
        hang_want <= hang_mul[11:6];
    end

    // ---------------- step tick ----------------
    logic [19:0] tick = 0;                    // 2^20 = 1_048_576 > 1_000_000
    // With the pen up the CD starts and stops gently, so that it swings less.
    logic        near_end = 0, mid_end = 0;
    logic [19:0] last_tick = STEP_PERIOD - 1;     // clock cycles per step - 1
    always_ff @(posedge clk) begin
        near_end <= (i < 12) || (n - i <= 12);
        mid_end  <= (i < 36) || (n - i <= 36);
        last_tick <= (state == S_JOG)       ? JOG_PERIOD - 1
                   : (state == S_TURN)      ? TURN_PERIOD - 1
                   : (!pen && near_end)     ? STEP_PERIOD*5/2 - 1
                   : (!pen && mid_end && !sw_s[8]) ? STEP_PERIOD*3/2 - 1
                   : sw_s[8]                ? SLOW_PERIOD - 1 : STEP_PERIOD - 1;
    end
    wire tick_start = (tick == 0);
    wire tick_last  = (tick >= last_tick);
    always_ff @(posedge clk)
        if (rst) tick <= 0;
        else     tick <= tick_last ? 0 : tick + 1;
    wire pulse_win = (tick >= PULSE_START) && (tick < PULSE_START + PULSE_LEN);

    logic signed [16:0] p1, p2;          // current belt position (steps from HOME)
    logic        [17:0] acc1, acc2;      // DDA accumulators
    logic        d1, d2;                 // 1 = lengthen belt
    logic        s1, s2;                 // step this tick
    logic        running;                // a full tick has started in this segment
    logic        inv1 = 0, inv2 = 0;     // motor direction options, locked while drawing
    logic [26:0] wait_cnt;               // up to 1.3 s; checked below
    initial if (SETTLE >= 2**27 || PEN_WAIT >= 2**27 || TURN_PERIOD >= 2**20
                || STEP_PERIOD*5/2 >= 2**20 || SLOW_PERIOD >= 2**20 || JOG_PERIOD >= 2**20)
        $error("a time setting does not fit its counter");

    wire signed [16:0] dl1 = tgt1 - p1;
    wire signed [16:0] dl2 = tgt2 - p2;
    wire        [16:0] ab1 = dl1[16] ? -dl1 : dl1;
    wire        [16:0] ab2 = dl2[16] ? -dl2 : dl2;

    wire [17:0] acc1_n = acc1 + a1;
    wire [17:0] acc2_n = acc2 + a2;
    wire        st1    = (acc1_n >= n);
    wire        st2    = (acc2_n >= n);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= S_JOG; addr <= 0; pen <= 0;
            p1 <= 0; p2 <= 0; s1 <= 0; s2 <= 0; d1 <= 0; d2 <= 0;
            acc1 <= 0; acc2 <= 0; i <= 0; n <= 0; a1 <= 0; a2 <= 0; wait_cnt <= 0;
            running <= 0; kin_go <= 0; at_end <= 0; hung <= 0;
        end else begin
            kin_go <= 1'b0;
            if (state == S_JOG || state == S_DONE)
                case (sw_s[10:9])
                    2'b00: lift <= 6'd0;
                    2'b01: lift <= 6'd20;     // about 5.5 mm
                    2'b10: lift <= 6'd26;     // about 7 mm
                    2'b11: lift <= 6'd32;     // about 8.5 mm
                endcase
            case (state)
            // manual jog to bring the pen to HOME
            S_JOG: begin
                pen <= sw_s[3];
                inv1 <= sw_s[4];
                inv2 <= sw_s[5];
                d1  <= sw_s[2];
                d2  <= sw_s[2];
                if (tick_start) begin
                    s1 <= sw_s[0];
                    s2 <= sw_s[1];
                end
                if (start && ready) begin
                    p1 <= 0; p2 <= 0;       // this spot is HOME
                    at_end <= 0;
                    s1 <= 0; s2 <= 0;
                    pen <= 0;
                    addr <= 0;
                    state <= S_FETCH;
                end
            end
            S_FETCH:  state <= S_READ;      // address -> ROM
            S_READ: begin                   // RAM -> word
                kin_go <= 1'b1;
                state  <= S_KIN;
            end
            S_KIN: if (kin_done) state <= S_DECODE;
            S_DECODE: begin
                wait_cnt <= 0;
                running  <= 0;
                if (pen_want == pen) state <= S_AIM;
                else                 state <= pen_want ? S_SETTLE : S_TURN;
                if (pen_want != pen && !pen_want) pen <= 1'b0;
            end
            S_SETTLE: begin                 // let the CD stop swinging
                wait_cnt <= wait_cnt + 1;
                if (wait_cnt == SETTLE - 1) begin pen <= 1'b1; state <= S_TURN; end
            end
            S_TURN: begin                   // turn the servo; the motors cancel the tilt
                if (tick_start) begin
                    running <= 1;
                    s1 <= (hung != hang_want);
                    s2 <= (hung != hang_want);
                    d1 <= (hung > hang_want);           // hangs too high: lengthen both belts
                    d2 <= (hung > hang_want);
                    if (hung < hang_want) begin hung <= hung + 1'b1; p1 <= p1 - 1; p2 <= p2 - 1; end
                    if (hung > hang_want) begin hung <= hung - 1'b1; p1 <= p1 + 1; p2 <= p2 + 1; end
                end
                if (tick_last && running) begin
                    s1 <= 0; s2 <= 0;
                    if (turn == (pen ? 7'd64 : 7'd0) && turn_old == {4{turn}} && hung == hang_want) begin
                        wait_cnt <= 0;
                        state <= S_PEN;
                    end
                end
            end
            S_PEN: begin                    // short rest
                wait_cnt <= wait_cnt + 1;
                if (wait_cnt == PEN_WAIT - 1) state <= S_AIM;
            end
            S_AIM: begin                    // with the pen up the CD hangs "lift" higher
                if (!pen) hung <= at_end ? 6'd0 : lift;
                tgt1 <= at_end ? 17'sd0 : pen ? k_t1 : k_t1 - $signed({1'b0, lift});
                tgt2 <= at_end ? 17'sd0 : pen ? k_t2 : k_t2 - $signed({1'b0, lift});
                state <= S_SETUP;
            end
            S_SETUP: begin
                d1 <= ~dl1[16];  d2 <= ~dl2[16];
                a1 <= ab1;       a2 <= ab2;
                n  <= (ab1 > ab2) ? ab1 : ab2;
                acc1 <= 0; acc2 <= 0; i <= 0;
                s1 <= 0; s2 <= 0; running <= 0;
                if (ab1 == 0 && ab2 == 0) begin
                    state <= S_NEXT;
                end else
                    state <= S_MOVE;
            end
            S_MOVE: begin
                if (tick_start) begin       // decide which motors step this tick
                    running <= 1;
                    s1 <= st1;  acc1 <= st1 ? acc1_n - n : acc1_n;
                    s2 <= st2;  acc2 <= st2 ? acc2_n - n : acc2_n;
                    if (st1) p1 <= d1 ? p1 + 1 : p1 - 1;
                    if (st2) p2 <= d2 ? p2 + 1 : p2 - 1;
                end
                if (tick_last && running) begin
                    s1 <= 0; s2 <= 0;
                    if (i == n - 1) begin
                        state <= S_NEXT;
                    end else
                        i <= i + 1;
                end
            end
            S_NEXT: begin
                if (at_end) state <= S_DONE;
                else if (addr == count - 1'b1) begin   // last point: pen up, go HOME
                    at_end <= 1'b1;
                    state  <= S_DECODE;
                end else begin
                    addr  <= addr + 1'b1;
                    state <= S_FETCH;
                end
            end
            S_DONE: begin
                s1 <= 0; s2 <= 0;
                if (start && ready) begin   // press again to draw from HOME
                    at_end <= 0;
                    addr <= 0;
                    state <= S_FETCH;
                end
            end
            default: state <= S_JOG;
            endcase
        end
    end

    // servo position follows "pen", one part per tick
    always_ff @(posedge clk)
        if (rst) begin turn <= 0; turn_old <= 0; end
        else if (tick_last) begin
            turn_old <= {turn_old[20:0], turn};
            if (state == S_TURN || state == S_JOG || !pen) begin
                if (pen && turn != 64)       turn <= turn + 1'b1;
                else if (!pen && turn != 0)  turn <= turn - 1'b1;
            end
        end

    // ---------------- outputs ----------------
    assign stepL = s1 & pulse_win;
    assign stepR = s2 & pulse_win;
    assign dirL  = d1 ^ inv1;
    assign dirR  = d2 ^ inv2;

    servo_pwm u_servo (.clk(clk), .rst(rst), .turn(turn), .flip(sw_s[6]), .pwm(servo_pwm));

    assign led = {link_err, ready, pen, state == S_DONE, busy};
endmodule

// Two-flip-flop synchroniser for signals from outside the FPGA
module sync2 (
    input  logic clk,
    input  logic d,
    output logic  q
);
    logic m;
    always_ff @(posedge clk) begin
        m <= d;
        q <= m;
    end
endmodule

// 50 Hz servo PWM. Tune UP and DOWN on the real gondola.
module servo_pwm (
    input  logic       clk,
    input  logic       rst,
    input  logic [6:0] turn,       // 0 = pen up ... 64 = pen down
    input  logic       flip,       // turn the other way
    output logic       pwm
);
    localparam PERIOD = 2_000_000; // 20 ms
    localparam UP     = 150_000;   // 1.5 ms
    localparam STEP   = 938;       // 64 x 9.38 us = 0.6 ms -> pen down at 0.9 ms (or 2.1 ms)
    logic [20:0] cnt = 0;
    logic [16:0] shift = 0;
    logic [20:0] high = UP;
    always_ff @(posedge clk) begin
        shift <= turn * STEP;
        if (rst) begin cnt <= 0; pwm <= 0; end
        else begin
            cnt <= (cnt == PERIOD-1) ? 21'd0 : cnt + 1'b1;
            if (cnt == PERIOD-1) high <= flip ? UP + shift : UP - shift;   // new width once per pulse
            pwm <= (cnt < high);
        end
    end
endmodule

// Receives one drawing over a serial wire and stores it.
//   'P' 'B' = store only (press btnU), 'P' 'G' = store and draw at once
//   then: point count (2 bytes) | 3 bytes per point | 16-bit sum of all count and point bytes
//   point = {pen, 6'b0, x[8]}, x[7:0], y[7:0]
module path_receiver #(parameter DIV = 868) (
    input  logic        clk,
    input  logic        rx,
    input  logic        block,
    input  logic [12:0] raddr,
    output logic [17:0] rdata,
    output logic [12:0] count = '0,
    output logic        ready = 1'b0,
    output logic        err   = 1'b0,
    output logic        go    = 1'b0            // one pulse: good packet that wants to be drawn
);
    // ---------------- serial receiver ----------------
    wire         rx_s;
    sync2 u_s (.clk(clk), .d(rx), .q(rx_s));
    logic        active = 0;
    logic [15:0] div = 0;
    logic [3:0]  n = 0;
    logic [7:0]  sh, b;
    logic        got = 0;                       // one pulse per received byte
    logic [20:0] quiet = 0;                     // clocks since the last byte
    wire         gap = quiet[20];               // 10 ms of silence
    always_ff @(posedge clk) begin
        got <= 1'b0;
        if (got || active) quiet <= '0;
        else if (!gap)     quiet <= quiet + 1'b1;
        if (!active) begin
            n <= 0; div <= 0;
            if (!rx_s) active <= 1'b1;
        end else begin
            div <= (div == DIV-1) ? 16'd0 : div + 1'b1;
            if (div == DIV/2) begin             // middle of a bit
                n <= n + 1'b1;
                if (n == 0 && rx_s) active <= 1'b0;             // not a real start bit
                else if (n >= 1 && n <= 8) sh <= {rx_s, sh[7:1]};
                else if (n == 9) begin active <= 1'b0; b <= sh; got <= rx_s; end
            end
        end
    end

    // ---------------- packet ----------------
    typedef enum logic [3:0] {R_P, R_B, R_CH, R_CL, R_0, R_1, R_2, R_SH, R_SL} rx_t;
    rx_t         st = R_P;
    logic [12:0] total = 0, w = 0;
    logic [15:0] sum = 0;
    logic [7:0]  sum_h = 0;
    logic        want_go = 0;
    logic        pen_b, x8;
    logic [7:0]  x7;
    logic        we = 0;
    logic [12:0] waddr = 0;
    logic [17:0] wdata = 0;
    (* ram_style = "block" *) logic [17:0] mem [0:8191];
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
    always_ff @(posedge clk) begin
        we <= 1'b0;
        go <= 1'b0;
        if (st != R_P && (gap || block)) begin  // cable pulled out, or drawing started
            st <= R_P;
            if (st != R_B) err <= 1'b1;
        end else if (got) case (st)
            R_P:  if (b == 8'h50 && !block) st <= R_B;
            R_B:  if (b == 8'h42 || b == 8'h47) begin st <= R_CH; want_go <= (b == 8'h47); sum <= 0; w <= 0; ready <= 1'b0; err <= 1'b0; end
                  else st <= R_P;
            R_CH: begin total[12:8] <= b[4:0]; sum <= sum + b; st <= R_CL; end
            R_CL: begin
                total[7:0] <= b; sum <= sum + b;
                if (total[12:8] == 0 && b == 0) begin st <= R_P; err <= 1'b1; end
                else st <= R_0;
            end
            R_0:  begin pen_b <= b[7]; x8 <= b[0]; sum <= sum + b; st <= R_1; end
            R_1:  begin x7 <= b; sum <= sum + b; st <= R_2; end
            R_2:  begin
                we <= 1'b1; waddr <= w; wdata <= {pen_b, x8, x7, b}; sum <= sum + b;
                w  <= w + 1'b1;
                st <= (w == total - 1'b1) ? R_SH : R_0;
            end
            R_SH: begin sum_h <= b; st <= R_SL; end
            R_SL: begin
                st <= R_P;
                if ({sum_h, b} == sum) begin ready <= 1'b1; count <= total; go <= want_go; end
                else err <= 1'b1;
            end
            default: st <= R_P;
        endcase
    end
endmodule

// Picture point -> belt position of both motors, in steps from HOME.
// Bilinear interpolation in belt_lut; the right belt is the mirror image of the left one.
//   steps = (sum of 4 table values x weights) / (256 x 8)
module kinematics (
    input  logic               clk,
    input  logic               go,
    input  logic [8:0]         x,
    input  logic [7:0]         y,
    output logic               done = 1'b0,
    output logic signed [16:0] t1 = '0,
    output logic signed [16:0] t2 = '0
);
    logic               run = 0, right = 0;
    logic [1:0]         k = 0;                  // which of the 4 table corners
    logic [2:0]         ph = 0;
    logic [8:0]         xx = 0;
    logic [4:0]         row, col;
    logic [4:0]         wx, wy;
    logic [9:0]         weight;
    wire signed  [13:0] v;
    logic signed [24:0] prod;
    logic signed [26:0] acc = 0;
    wire signed  [26:0] rounded = acc + 27'sd1024;
    belt_lut u_lut (.clk(clk), .row(row), .col(col), .v(v));

    always_ff @(posedge clk) begin
        done <= 1'b0;
        // free-running small pipeline, each corner waits 6 clocks
        row    <= {1'b0, y[7:4]} + k[1];
        col    <= xx[8:4] + k[0];
        wx     <= k[0] ? {1'b0, xx[3:0]} : 5'd16 - xx[3:0];
        wy     <= k[1] ? {1'b0, y[3:0]}  : 5'd16 - y[3:0];
        weight <= wx * wy;
        prod   <= v * $signed({1'b0, weight});
        if (go) begin
            run <= 1'b1; right <= 1'b0; k <= 0; ph <= 0; acc <= 0; xx <= x;
        end else if (run) begin
            ph <= ph + 1'b1;
            if (ph == 5) acc <= acc + prod;
            if (ph == 7) begin
                k <= k + 1'b1;
                if (k == 3) begin
                    acc <= 0;
                    if (!right) begin
                        t1 <= rounded >>> 11; right <= 1'b1; xx <= 9'd320 - x;
                    end else begin
                        t2 <= rounded >>> 11; run <= 1'b0; done <= 1'b1;
                    end
                end
            end
        end
    end
endmodule
