// How to use
//   1. Live picture: look at the VGA monitor or run camera_view.py on a laptop.
//   2. btnU = take a photo after 3 seconds (led15, led14, led13 count down).
//      The picture then changes to the pen lines that will be drawn.
//   3. btnD = send the lines to the motor board.   btnU = back to the live picture.
//   btnC = restart everything
// Switches
//   sw0 = FPGA colour bars on VGA     sw1 = use the other byte of each pixel
//   sw2 = camera colour bars (then btnC)
//   sw3 = show the photo instead of the lines
//   sw4 = mirror left-right           sw5 = turn upside down (set both before the photo)
//   sw7:sw6 = amount of detail: 00 normal, 01 little, 10 more, 11 most
// LEDs
//   led0-led5 = camera status as in camera_test, led6 = noisy line was repaired
//   led7 = photo taken   led8 = calculating   led9 = lines ready   led10 = sending
//   led11 = drawing was cut off because it has too many points

module portrait_cam #(
    parameter MS = 100_000,          // clock cycles per millisecond
    parameter SCCB_Q = 250,          // clock cycles per quarter SIOC bit (100 kHz)
    parameter UART_DIV = 50,         // laptop: 2 Mbaud
    parameter LINK_DIV = 868,        // motor board: 115200 baud
    parameter TIMEOUT = 300 * MS,    // go on if no camera frame arrives
    parameter COUNTDOWN = 1000 * MS  // one countdown step
) (
    input  logic        clk,
    input  logic        btnC,
    input  logic        btnU,
    input  logic        btnD,
    input  logic [7:0]  sw,
    output logic [15:0] led,
    // camera
    input  logic [7:0]  cam_d,
    input  logic        cam_pclk,
    input  logic        cam_vsync,
    input  logic        cam_href,
    output logic        cam_xclk,
    output logic        cam_sioc,
    inout  wire         cam_siod,
    output logic        cam_reset,    // active low
    output logic        cam_pwdn,     // active high
    // motor board
    output logic        link_tx,
    // VGA
    output logic [3:0]  vgaRed,
    output logic [3:0]  vgaGreen,
    output logic [3:0]  vgaBlue,
    output logic        Hsync,
    output logic        Vsync,
    // USB serial to the laptop
    output logic        RsTx
);
    wire       rst, up_s, down_s;
    wire [7:0] sw_s;
    sync2 #(1) u_r (.clk(clk), .d(btnC), .q(rst));
    sync2 #(1) u_u (.clk(clk), .d(btnU), .q(up_s));
    sync2 #(1) u_d (.clk(clk), .d(btnD), .q(down_s));
    sync2 #(8) u_s (.clk(clk), .d(sw),   .q(sw_s));
    wire up, down;                    // one pulse per press
    press #(.WAIT(20*MS)) u_pu (.clk(clk), .d(up_s),   .p(up));
    press #(.WAIT(20*MS)) u_pd (.clk(clk), .d(down_s), .p(down));

    // 25 MHz for the camera (XCLK) and a 25 MHz tick for VGA
    logic [1:0] div = 0;
    always_ff @(posedge clk) div <= div + 1'b1;
    assign cam_xclk = div[1];
    wire   pix_tick = (div == 2'd3);
    assign cam_pwdn = 1'b0;

    // ---------------- control ----------------
    typedef enum logic [2:0] {
        P_LIVE, P_COUNT, P_SHOT, P_EDGE, P_TRACE, P_READY, P_SEND
    } state_t;
    state_t      state = P_LIVE;
    logic [28:0] timer = 0;
    logic [1:0]  left3 = 0;
    logic        edge_go = 0, trace_go = 0, send_go = 0;
    wire         edge_done, trace_done, send_done;
    wire         frame_end, tx_freeze, full;
    wire         held  = (state != P_LIVE) && (state != P_COUNT);   // keep this photo
    wire         lines = (state == P_READY || state == P_SEND) && !sw_s[3];

    always_ff @(posedge clk) begin
        edge_go <= 0; trace_go <= 0; send_go <= 0;
        if (rst) begin
            state <= P_LIVE; timer <= 0; left3 <= 0;
        end else case (state)
            P_LIVE:  begin timer <= 0; left3 <= 2'd3; if (up) state <= P_COUNT; end
            P_COUNT: if (timer == COUNTDOWN-1) begin
                         timer <= 0; left3 <= left3 - 1'b1;
                         if (left3 == 1) state <= P_SHOT;
                     end else timer <= timer + 1'b1;
            P_SHOT:  begin                      // finish the running frame, then keep it
                         timer <= timer + 1'b1;
                         if (frame_end || timer == TIMEOUT) begin edge_go <= 1; state <= P_EDGE; end
                     end
            P_EDGE:  if (edge_done)  begin trace_go <= 1; state <= P_TRACE; end
            P_TRACE: if (trace_done) state <= P_READY;
            P_READY: if (up) state <= P_LIVE;
                     else if (down) begin send_go <= 1; state <= P_SEND; end
            P_SEND:  if (send_done) state <= P_READY;
            default: state <= P_LIVE;
        endcase
    end

    wire [6:0] cam_led;
    assign led = {state == P_COUNT && left3 >= 1, state == P_COUNT && left3 >= 2,
                  state == P_COUNT && left3 >= 3, 1'b0,
                  full && held, state == P_SEND, state == P_READY,
                  state == P_EDGE || state == P_TRACE, held, cam_led};

    // ---------------- camera ----------------
    cam_config #(.MS(MS), .Q(SCCB_Q)) u_cfg (
        .clk(clk), .rst(rst), .colorbar(sw_s[2]),
        .cam_reset(cam_reset), .sioc(cam_sioc), .siod(cam_siod),
        .done(cam_led[0]), .ack_ok(cam_led[1]));

    wire        we;
    wire [16:0] waddr, vaddr, taddr, eaddr;
    wire [7:0]  wdata, rdata, tdata;
    cam_capture #(.MS(MS)) u_cap (
        .clk(clk), .rst(rst), .swap(sw_s[1]), .freeze(held | tx_freeze),
        .mirror(sw_s[4]), .flip(sw_s[5]),
        .d(cam_d), .pclk(cam_pclk), .vsync(cam_vsync), .href(cam_href),
        .we(we), .addr(waddr), .y(wdata), .frame_end(frame_end),
        .pclk_alive(cam_led[2]), .frame_blink(cam_led[3]),
        .lines_ok(cam_led[4]), .bytes_ok(cam_led[5]), .glitch(cam_led[6]));

    frame_buffer u_fb (
        .clk(clk), .we(we), .waddr(waddr), .wdata(wdata),
        .taddr(taddr), .tdata(tdata),
        .raddr(state == P_EDGE ? eaddr : vaddr), .rdata(rdata));

    // ---------------- photo -> edge map -> strokes -> motor board ----------------
    wire        ew;
    wire [16:0] ewaddr;
    wire [1:0]  ewdata;
    logic [12:0] target;                        // wanted number of strong edge pixels
    always_ff @(posedge clk) case (sw_s[7:6])
        2'b00: target <= 13'd1500;
        2'b01: target <= 13'd900;
        2'b10: target <= 13'd2200;
        2'b11: target <= 13'd3200;
    endcase
    edge_detect u_edge (
        .clk(clk), .rst(rst), .go(edge_go), .target(target), .done(edge_done),
        .raddr(eaddr), .rdata(rdata), .we(ew), .waddr(ewaddr), .wdata(ewdata));

    wire [12:0] npts, paddr;
    wire [17:0] pdata;
    wire        line_v, line_t;                 // drawn-line maps for VGA and laptop
    tracer u_trace (
        .clk(clk), .rst(rst), .go(trace_go), .done(trace_done),
        .ew(ew), .ewaddr(ewaddr), .ewdata(ewdata),
        .npts(npts), .full(full), .paddr(paddr), .pdata(pdata),
        .vaddr(vaddr), .vline(line_v), .taddr(taddr), .tline(line_t));

    link_sender #(.DIV(LINK_DIV)) u_link (
        .clk(clk), .rst(rst), .go(send_go), .npts(npts), .paddr(paddr), .pdata(pdata),
        .done(send_done), .tx(link_tx));

    // ---------------- displays ----------------
    usb_sender #(.DIV(UART_DIV), .TIMEOUT(TIMEOUT)) u_usb (
        .clk(clk), .rst(rst), .frame_end(frame_end), .status(cam_led[5:0]),
        .freeze(tx_freeze), .addr(taddr),
        .data(lines ? (line_t ? 8'h00 : 8'hFE) : tdata), .tx(RsTx));
    vga_view u_vga (
        .clk(clk), .rst(rst), .tick(pix_tick), .bars(sw_s[0]),
        .raddr(vaddr), .rdata(lines ? (line_v ? 8'h00 : 8'hFF) : rdata),
        .r(vgaRed), .g(vgaGreen), .b(vgaBlue), .hs(Hsync), .vs(Vsync));
endmodule

// One clean pulse per button press
module press #(parameter WAIT = 2_000_000) (
    input  logic clk,
    input  logic d,
    output logic p = 1'b0
);
    logic        on = 0;
    logic [21:0] c = 0;
    always_ff @(posedge clk) begin
        p <= 1'b0;
        if (d == on) c <= 0;
        else if (c == WAIT) begin on <= d; p <= d; c <= 0; end
        else c <= c + 1'b1;
    end
endmodule

// 3 x 3 window over a stream of pixels (320 per line), with two line buffers.
// w = {row0, row1, row2}, each {left, middle, right}. "en" at most every 3 clocks.
module window3 #(parameter B = 8) (
    input  logic             clk,
    input  logic             start,
    input  logic             en,
    input  logic [B-1:0]     d,
    output logic [9*B-1:0]   w
);
    (* ram_style = "distributed" *) logic [B-1:0] l0 [0:319];   // previous line
    (* ram_style = "distributed" *) logic [B-1:0] l1 [0:319];   // line before that
    logic [B-1:0] q0, q1;
    logic [8:0]   col = 0;
    logic [B-1:0] a0, a1, a2, b0, b1, b2, c0, c1, c2;
    assign w = {a0, a1, a2, b0, b1, b2, c0, c1, c2};
    always_ff @(posedge clk) begin
        q0 <= l0[col];
        q1 <= l1[col];
        if (start) col <= 0;
        else if (en) begin
            l0[col] <= d;
            l1[col] <= q0;
            col <= (col == 319) ? 9'd0 : col + 1'b1;
            {a0, a1, a2} <= {a1, a2, q1};
            {b0, b1, b2} <= {b1, b2, q0};
            {c0, c1, c2} <= {c1, c2, d};
        end
    end
endmodule

// 3 x 3 smoothing:   1 2 1
//                    2 4 2   / 16
//                    1 2 1
module blur3 (
    input  logic       clk,
    input  logic       start,
    input  logic       en,
    input  logic [7:0] d,
    output logic [7:0] q
);
    wire [7:0] a0, a1, a2, b0, b1, b2, c0, c1, c2;
    window3 #(8) u_w (.clk(clk), .start(start), .en(en), .d(d),
                      .w({a0, a1, a2, b0, b1, b2, c0, c1, c2}));
    logic [9:0]  s0, s1, s2;
    wire  [11:0] sum = {2'b0, s0} + {1'b0, s1, 1'b0} + {2'b0, s2};
    always_ff @(posedge clk) begin
        s0 <= {2'b0, a0} + {1'b0, a1, 1'b0} + {2'b0, a2};
        s1 <= {2'b0, b0} + {1'b0, b1, 1'b0} + {2'b0, b2};
        s2 <= {2'b0, c0} + {1'b0, c1, 1'b0} + {2'b0, c2};
        q  <= sum[11:4];
    end
endmodule

// Edge detector. Runs over the photo twice, one pixel every 8 clocks (about 13 ms):
//   pass 1: blur x4 -> Sobel -> thinning -> histogram of edge strength
//   then:   choose the threshold so that about "target" pixels are strong edges
//   pass 2: same again, writes {strong, weak} for every pixel into the edge map
module edge_detect (
    input  logic        clk,
    input  logic        rst,
    input  logic        go,
    input  logic [12:0] target,
    output logic        done = 1'b0,
    output logic [16:0] raddr = '0,
    input  logic [7:0]  rdata,
    output logic        we = 1'b0,
    output logic [16:0] waddr = '0,
    output logic [1:0]  wdata = '0
);
    localparam LAT  = 6*322;                     // delay of the six windows, in pixels
    localparam LAST = 76800 + LAT - 1;

    typedef enum logic [2:0] {E_IDLE, E_CLEAR, E_RUN, E_PICK, E_LEVEL} state_t;
    state_t      state = E_IDLE;
    logic        pass2 = 0;
    logic [2:0]  ph = 0;
    logic [16:0] i = 0;                          // pixel going in
    logic        en = 0, start = 0;
    logic [7:0]  din = 0;

    // ---------------- smoothing ----------------
    wire [7:0] s1, s2, s3, s4;
    blur3 u_b1 (.clk(clk), .start(start), .en(en), .d(din), .q(s1));
    blur3 u_b2 (.clk(clk), .start(start), .en(en), .d(s1),  .q(s2));
    blur3 u_b3 (.clk(clk), .start(start), .en(en), .d(s2),  .q(s3));
    blur3 u_b4 (.clk(clk), .start(start), .en(en), .d(s3),  .q(s4));

    // ---------------- Sobel: how strong is the edge, and in which direction ----------------
    wire [7:0] a0, a1, a2, b0, b1, b2, c0, c1, c2;
    window3 #(8) u_sw (.clk(clk), .start(start), .en(en), .d(s4),
                       .w({a0, a1, a2, b0, b1, b2, c0, c1, c2}));
    logic [9:0]         r, l, t, u;              // right, left, top, under
    logic signed [10:0] gx, gy;
    logic [9:0]         ax, ay;
    logic               nx, ny;
    logic [13:0]        ax5, ax12, ay5, ay12;
    logic [10:0]        m1, mag;
    logic               d1, dirs_same;
    logic [1:0]         dir;
    always_ff @(posedge clk) begin
        r <= {2'b0, a2} + {1'b0, b2, 1'b0} + {2'b0, c2};
        l <= {2'b0, a0} + {1'b0, b0, 1'b0} + {2'b0, c0};
        u <= {2'b0, c0} + {1'b0, c1, 1'b0} + {2'b0, c2};
        t <= {2'b0, a0} + {1'b0, a1, 1'b0} + {2'b0, a2};
        gx <= $signed({1'b0, r}) - $signed({1'b0, l});
        gy <= $signed({1'b0, u}) - $signed({1'b0, t});
        ax <= gx[10] ? 10'(-gx) : gx[9:0];
        ay <= gy[10] ? 10'(-gy) : gy[9:0];
        nx <= gx[10];  ny <= gy[10];
        ax5  <= {2'b0, ax, 2'b0} + ax;            ay5  <= {2'b0, ay, 2'b0} + ay;
        ax12 <= {1'b0, ax, 3'b0} + {ax, 2'b0};    ay12 <= {1'b0, ay, 3'b0} + {ay, 2'b0};
        m1   <= {1'b0, ax} + ay;
        dirs_same <= (nx == ny);
        mag  <= m1;
        dir  <= (ax5 > ay12) ? 2'd0 : (ay5 > ax12) ? 2'd2 : dirs_same ? 2'd1 : 2'd3;
    end

    // ---------------- thinning: keep only the ridge of each edge ----------------
    wire [12:0] p0, p1, p2, q0, q1, q2, r0, r1, r2;
    window3 #(13) u_nw (.clk(clk), .start(start), .en(en), .d({dir, mag}),
                        .w({p0, p1, p2, q0, q1, q2, r0, r1, r2}));
    logic [10:0] na, nb, nm, thin;
    always_ff @(posedge clk) begin
        nm <= q1[10:0];
        case (q1[12:11])
            2'd0: begin na <= q0[10:0]; nb <= q2[10:0]; end
            2'd1: begin na <= p0[10:0]; nb <= r2[10:0]; end
            2'd2: begin na <= p1[10:0]; nb <= r1[10:0]; end
            2'd3: begin na <= p2[10:0]; nb <= r0[10:0]; end
        endcase
        thin <= (nm > na && nm >= nb) ? nm : 11'd0;
    end

    // ---------------- position of the pixel coming out ----------------
    logic [8:0]  ox = 0;
    logic [7:0]  oy = 0;
    logic [16:0] oaddr = 0;
    logic        ovalid = 0;
    logic        in_area = 0;                     // 8-pixel border is ignored
    logic [10:0] val = 0;

    // ---------------- histogram ----------------
    logic [16:0] hist [0:1023];
    logic [16:0] hq;
    logic        hw = 0;
    logic [9:0]  ha = 0;
    logic [16:0] hd = 0;
    always_ff @(posedge clk) begin
        if (hw) hist[ha] <= hd;
        hq <= hist[ha];
    end
    logic [17:0] total = 0;
    logic [1:0]  wait2 = 0;
    logic [10:0] hi = 0, lo = 0;

    always_ff @(posedge clk) begin
        done <= 1'b0; we <= 1'b0; hw <= 1'b0; en <= 1'b0; start <= 1'b0;
        if (rst) state <= E_IDLE;
        else case (state)
        E_IDLE: begin
            pass2 <= 1'b0; ha <= 0; hd <= 0; i <= 0; ph <= 0;
            if (go) begin state <= E_CLEAR; hw <= 1'b1; end
        end
        E_CLEAR: begin                           // empty the histogram
            start <= 1'b1;
            hw <= 1'b1; ha <= ha + 1'b1;
            if (ha == 1023) begin hw <= 1'b0; state <= E_RUN; end
        end
        E_RUN: begin
            ph <= ph + 1'b1;
            case (ph)
            3'd0: begin                          // result of the previous step
                raddr  <= (i < 76800) ? i : 17'd0;
                ovalid <= (i >= LAT);
                if (i == LAT) begin ox <= 0; oy <= 0; oaddr <= 0; end
                else begin
                    oaddr <= oaddr + 1'b1;
                    if (ox == 319) begin ox <= 0; oy <= oy + 1'b1; end
                    else ox <= ox + 1'b1;
                end
            end
            3'd1: in_area <= ovalid && ox >= 8 && ox < 312 && oy >= 8 && oy < 232;
            3'd3: din <= (i < 76800) ? rdata : 8'd0;
            3'd4: val <= in_area ? thin : 11'd0;
            3'd5: begin
                ha <= val[10:1];
                we <= pass2 && ovalid;
                waddr <= oaddr;
                wdata <= {val >= hi, val >= lo};
            end
            3'd7: begin
                hd <= hq + 1'b1;                 // histogram bin + 1
                hw <= !pass2 && in_area;
                en <= 1'b1;
                i  <= i + 1'b1;
                if (i == LAST) begin
                    en <= 1'b0; i <= 0; ph <= 0;
                    if (pass2) begin state <= E_IDLE; done <= 1'b1; end
                    else begin state <= E_PICK; ha <= 10'd1023; total <= 0; wait2 <= 0; end
                end
            end
            default: ;
            endcase
        end
        E_PICK: begin                            // add up bins from the strongest down
            wait2 <= wait2 + 1'b1;
            if (wait2 == 2) total <= total + hq;
            if (wait2 == 3) begin
                if (total >= target || ha == 12) state <= E_LEVEL;
                else ha <= ha - 1'b1;
            end
        end
        E_LEVEL: begin                           // weak = 3/8 of strong
            hi <= {ha, 1'b0};
            lo <= ({ha, 1'b0} >> 2) + ({ha, 1'b0} >> 3);
            start <= 1'b1; pass2 <= 1'b1; state <= E_RUN;
        end
        default: state <= E_IDLE;
        endcase
    end
endmodule

// Turns the edge map into pen strokes.
//   1. Look through the whole map for the strong pixel nearest to the pen (0.8 ms).
//   2. Follow the line in both directions, pixel by pixel, erasing it on the way.
//   3. Lines shorter than MINLEN pixels are thrown away.
//   4. Save every 4th pixel as a point {pen, x, y}, starting at the nearer end.
module tracer #(parameter MINLEN = 16) (
    input  logic        clk,
    input  logic        rst,
    input  logic        go,
    output logic        done = 1'b0,
    input  logic        ew,                      // edge map writes from edge_detect
    input  logic [16:0] ewaddr,
    input  logic [1:0]  ewdata,
    output logic [12:0] npts = '0,
    output logic        full = 1'b0,
    input  logic [12:0] paddr,
    output logic [17:0] pdata,
    input  logic [16:0] vaddr,
    output logic        vline,
    input  logic [16:0] taddr,
    output logic        tline
);
    // ---------------- memories ----------------
    (* ram_style = "block" *) logic [1:0] emap [0:76799];       // {strong, weak}
    logic [16:0] ma = 0;
    logic        mclr = 0;
    logic [1:0]  mq;
    wire  [16:0] mad = ew ? ewaddr : ma;
    always_ff @(posedge clk) begin
        if (ew || mclr) emap[mad] <= ew ? ewdata : 2'b00;
        mq <= emap[mad];
    end

    (* ram_style = "block" *) logic drawn_v [0:76799];          // two copies: VGA, laptop
    (* ram_style = "block" *) logic drawn_t [0:76799];
    logic        dw = 0;
    logic [16:0] da = 0;
    wire         dwe = ew | dw;
    wire  [16:0] dad = ew ? ewaddr : da;
    always_ff @(posedge clk) begin if (dwe) drawn_v[dad] <= ~ew; vline <= drawn_v[vaddr]; end
    always_ff @(posedge clk) begin if (dwe) drawn_t[dad] <= ~ew; tline <= drawn_t[taddr]; end

    (* ram_style = "block" *) logic [16:0] tbuf [0:4095];       // {half, index}: one line
    logic        bw = 0;
    logic [11:0] ba = 0;
    logic [16:0] bd = 0, bq;
    always_ff @(posedge clk) begin if (bw) tbuf[ba] <= bd; bq <= tbuf[ba]; end

    (* ram_style = "block" *) logic [17:0] path [0:8191];
    logic        pw = 0;
    logic [12:0] pa = 0;
    logic [17:0] pd = 0;
    always_ff @(posedge clk) begin if (pw) path[pa] <= pd; pdata <= path[paddr]; end

    function automatic logic [16:0] at(input logic [8:0] x, input logic [7:0] y);
        at = {1'b0, y, 8'd0} + {3'b000, y, 6'd0} + x;           // y*320 + x
    endfunction
    function automatic logic [9:0] far(input logic [8:0] x0, input logic [8:0] x1, input logic [7:0] y0, input logic [7:0] y1);
        far = {1'b0, (x0 > x1) ? x0 - x1 : x1 - x0} + {2'b0, (y0 > y1) ? y0 - y1 : y1 - y0};
    endfunction

    typedef enum logic [4:0] {
        T_IDLE, T_SCAN, T_FLUSH, T_BEGIN, T_LOOK, T_ADDR, T_WAIT, T_READ, T_TEST,
        T_TURN, T_MEASURE, T_CHECK, T_ORDER, T_FETCH, T_F1, T_F2, T_STORE, T_DONE
    } state_t;
    state_t state = T_IDLE;

    // ---------------- scan for the nearest strong pixel ----------------
    logic [8:0]  sx = 0, sx1, sx2;  logic [7:0] sy = 0, sy1, sy2;
    logic        v1 = 0, v2 = 0, v3 = 0, hit = 0;
    logic [8:0]  dx = 0;  logic [7:0] dy = 0;
    logic [9:0]  best_d = 0;
    logic [8:0]  bx = 0;  logic [7:0] by = 0;    // best start pixel
    logic        found = 0;
    logic [2:0]  fl = 0;

    // ---------------- following a line ----------------
    logic [8:0]  px = 0;  logic [7:0] py = 0;    // where the pen is now
    logic [8:0]  cx = 0, nx = 0;  logic [7:0] cy = 0, ny = 0;
    logic [2:0]  d = 0, k = 0, q = 0, first = 0;
    logic        has_first = 0, begin_a = 0, half = 0;
    logic [10:0] na = 0, nb = 0;                 // pixels in each half
    logic [8:0]  ex0 = 0, ex1 = 0;  logic [7:0] ey0 = 0, ey1 = 0;   // both ends
    logic [9:0]  dist0 = 0, dist1 = 0;
    logic        rev = 0;
    logic [11:0] len = 0, idx = 0;
    wire  [11:0] li = rev ? len - 1'b1 - idx : idx;
    wire  [11:0] li_b = li - na - 1'b1;
    logic        mid = 0;

    // preferred turn: straight, +45, -45, +90, -90 degrees; the first step tries all 8
    logic [2:0] turn;
    always_comb case (k)
        3'd0: turn = 3'd0;  3'd1: turn = 3'd1;  3'd2: turn = 3'd7;
        3'd3: turn = 3'd2;  default: turn = 3'd6;
    endcase

    always_ff @(posedge clk) begin
        done <= 0; mclr <= 0; dw <= 0; bw <= 0; pw <= 0;
        // scan pipeline (address -> memory -> distance -> compare)
        sx1 <= sx; sy1 <= sy; sx2 <= sx1; sy2 <= sy1;
        v2  <= v1;
        v3  <= v2 && (mq == 2'b11);
        dx  <= (sx1 > px) ? sx1 - px : px - sx1;
        dy  <= (sy1 > py) ? sy1 - py : py - sy1;
        if (v3 && (!found || ({1'b0, dx} + dy) < best_d)) begin
            found <= 1'b1; best_d <= {1'b0, dx} + dy; bx <= sx2; by <= sy2;
        end

        if (rst) begin
            state <= T_IDLE; v1 <= 0; npts <= 0; full <= 0;
        end else case (state)
        T_IDLE: begin
            v1 <= 0;
            if (go) begin
                npts <= 0; full <= 0; px <= 9'd160; py <= 8'd120;
                sx <= 0; sy <= 0; ma <= 0; v1 <= 1; found <= 0; state <= T_SCAN;
            end
        end
        T_SCAN: begin
            ma <= ma + 1'b1;
            if (sx == 319) begin sx <= 0; sy <= sy + 1'b1; end else sx <= sx + 1'b1;
            if (ma == 76799) begin v1 <= 0; fl <= 0; state <= T_FLUSH; end
        end
        T_FLUSH: begin
            fl <= fl + 1'b1;
            if (fl == 5) state <= found ? T_BEGIN : T_DONE;
        end
        T_BEGIN: begin
            cx <= bx; cy <= by; ex0 <= bx; ey0 <= by; ex1 <= bx; ey1 <= by;
            na <= 0; nb <= 0; half <= 0; d <= 0; k <= 0; has_first <= 0; begin_a <= 1;
            ma <= at(bx, by); mclr <= 1;
            state <= T_LOOK;
        end
        T_LOOK: begin                            // choose the next neighbour to test
            q <= begin_a ? k : d + turn;
            state <= T_ADDR;
        end
        T_ADDR: begin
            nx <= (q == 0 || q == 1 || q == 7) ? cx + 1'b1 : (q == 3 || q == 4 || q == 5) ? cx - 1'b1 : cx;
            ny <= (q == 1 || q == 2 || q == 3) ? cy + 1'b1 : (q == 5 || q == 6 || q == 7) ? cy - 1'b1 : cy;
            state <= T_WAIT;
        end
        T_WAIT: begin ma <= at(nx, ny); state <= T_READ; end
        T_READ: state <= T_TEST;
        T_TEST:
            if (mq[0] && ({1'b0, na} + nb < 2047)) begin        // go there and erase it
                mclr <= 1;
                bw <= 1; ba <= {half, half ? nb : na}; bd <= {nx, ny};
                if (half) begin nb <= nb + 1'b1; ex1 <= nx; ey1 <= ny; end
                else      begin na <= na + 1'b1; ex0 <= nx; ey0 <= ny; end
                if (begin_a) begin first <= q; has_first <= 1; end
                begin_a <= 0; cx <= nx; cy <= ny; d <= q; k <= 0;
                state <= T_LOOK;
            end else if (k == (begin_a ? 3'd7 : 3'd4)) state <= T_TURN;
            else begin k <= k + 1'b1; state <= T_LOOK; end
        T_TURN:
            if (!half) begin                     // back to the start, other direction
                half <= 1; begin_a <= 0; k <= 0; cx <= bx; cy <= by;
                d <= has_first ? first + 3'd4 : 3'd0;
                state <= T_LOOK;
            end else begin
                len <= {1'b0, na} + nb + 1'b1;
                state <= T_MEASURE;
            end
        T_MEASURE: begin
            dist0 <= far(ex0, px, ey0, py);
            dist1 <= far(ex1, px, ey1, py);
            state <= T_CHECK;
        end
        T_CHECK: begin
            rev <= dist0 > dist1; idx <= 0;
            if (len < MINLEN) begin
                sx <= 0; sy <= 0; ma <= 0; v1 <= 1; found <= 0; state <= T_SCAN;
            end else if ({1'b0, npts} + len[11:2] + 3 > 8191) begin full <= 1; state <= T_DONE; end
            else state <= T_ORDER;
        end
        T_ORDER: begin                           // one line = half A backwards, start, half B
            mid <= (li == na);
            ba  <= (li < na) ? {1'b0, na - 1'b1 - li[10:0]} : {1'b1, li_b[10:0]};
            state <= T_FETCH;
        end
        T_FETCH: state <= T_F1;
        T_F1: begin {cx, cy} <= mid ? {bx, by} : bq; state <= T_F2; end
        T_F2: begin da <= at(cx, cy); dw <= 1; state <= T_STORE; end
        T_STORE: begin
            if (idx[1:0] == 0 || idx == len - 1'b1) begin
                pw <= 1; pa <= npts; pd <= {idx != 0, cx, cy}; npts <= npts + 1'b1;
            end
            idx <= idx + 1'b1;
            if (idx == len - 1'b1) begin
                px <= cx; py <= cy;
                sx <= 0; sy <= 0; ma <= 0; v1 <= 1; found <= 0; state <= T_SCAN;
            end else state <= T_ORDER;
        end
        T_DONE: begin done <= 1; state <= T_IDLE; end
        default: state <= T_IDLE;
        endcase
    end
endmodule

// Sends the strokes to the motor board over one wire:
//   'P' 'B' | point count (2 bytes) | 3 bytes per point | 16-bit sum of all count and point bytes
module link_sender #(parameter DIV = 868) (
    input  logic        clk,
    input  logic        rst,
    input  logic        go,
    input  logic [12:0] npts,
    output logic [12:0] paddr = '0,
    input  logic [17:0] pdata,
    output logic        done = 1'b0,
    output logic        tx = 1'b1
);
    typedef enum logic [3:0] {L_IDLE, L_P, L_B, L_CH, L_CL, L_0, L_1, L_2, L_SH, L_SL, L_END} state_t;
    state_t      state = L_IDLE;
    logic [9:0]  sh = '1;
    logic [3:0]  left = 0;
    logic [15:0] div = 0;
    logic [15:0] sum = 0;
    logic [1:0]  settle = 0;
    logic [7:0]  b;
    logic        add;
    always_comb begin
        add = 1'b0; b = 8'h00;
        case (state)
            L_P:  b = 8'h50;
            L_B:  b = 8'h42;
            L_CH: begin b = {3'b0, npts[12:8]};          add = 1'b1; end
            L_CL: begin b = npts[7:0];                   add = 1'b1; end
            L_0:  begin b = {pdata[17], 6'b0, pdata[16]}; add = 1'b1; end
            L_1:  begin b = pdata[15:8];                 add = 1'b1; end
            L_2:  begin b = pdata[7:0];                  add = 1'b1; end
            L_SH: b = sum[15:8];
            L_SL: b = sum[7:0];
            default: ;
        endcase
    end
    always_ff @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin state <= L_IDLE; left <= 0; tx <= 1'b1; div <= 0; end
        else begin
            tx <= (left != 0) ? sh[0] : 1'b1;
            if (left != 0) begin
                settle <= 0;
                if (div == DIV-1) begin div <= 0; sh <= {1'b1, sh[9:1]}; left <= left - 1'b1; end
                else div <= div + 1'b1;
            end else if (state == L_IDLE) begin
                paddr <= 0; sum <= 0;
                if (go && npts != 0) state <= L_P;
                else if (go) done <= 1'b1;
            end else if (settle != 3) settle <= settle + 1'b1;   // memory read time
            else if (state == L_END) begin done <= 1'b1; state <= L_IDLE; end
            else begin
                sh <= {1'b1, b, 1'b0}; left <= 4'd10;
                if (add) sum <= sum + b;
                case (state)
                    L_P: state <= L_B;    L_B: state <= L_CH;
                    L_CH: state <= L_CL;  L_CL: state <= L_0;
                    L_0: state <= L_1;    L_1: state <= L_2;
                    L_2: begin
                        paddr <= paddr + 1'b1;
                        state <= (paddr == npts - 1'b1) ? L_SH : L_0;
                    end
                    L_SH: state <= L_SL;
                    default: state <= L_END;
                endcase
            end
        end
    end
endmodule

// Two-flip-flop synchroniser
module sync2 #(parameter W = 1) (
    input  logic         clk,
    input  logic [W-1:0] d,
    output logic  [W-1:0] q
);
    (* ASYNC_REG = "TRUE" *) logic [W-1:0] m;
    always_ff @(posedge clk) begin m <= d; q <= m; end
endmodule

// 320 x 240 x 8-bit true dual-port block RAM (76.8 KB)
// Port A: camera writes, or the USB sender reads while the picture is frozen.
// Port B: VGA reads.
module frame_buffer (
    input  logic        clk,
    input  logic        we,
    input  logic [16:0] waddr,
    input  logic [7:0]  wdata,
    input  logic [16:0] taddr,
    output logic [7:0]  tdata,
    input  logic [16:0] raddr,
    output logic [7:0]  rdata
);
    (* ram_style = "block" *) logic [7:0] mem [0:76799];
    wire [16:0] a = we ? waddr : taddr;
    always_ff @(posedge clk) begin
        if (we) mem[a] <= wdata;
        tdata <= mem[a];
    end
    always_ff @(posedge clk) rdata <= mem[raddr];
endmodule

// Freezes one complete camera frame and sends it to the laptop:
//   0xFF, LED status, then 76800 pixels (0..254, so 0xFF only ever marks a start)
module usb_sender #(parameter DIV = 50, parameter TIMEOUT = 30_000_000) (
    input  logic        clk,
    input  logic        rst,
    input  logic        frame_end,
    input  logic [5:0]  status,
    output logic        freeze = 1'b0,
    output logic [16:0] addr = '0,
    input  logic [7:0]  data,
    output logic        tx = 1'b1
);
    typedef enum logic [1:0] {W_FRAME, W_MARK, W_STATUS, W_PIXELS} state_t;
    state_t      state = W_FRAME;
    logic        seen = 1'b0;          // first frame boundary passed
    logic [24:0] timer = '0;
    logic [9:0]  sh = '1;              // stop bit, 8 data bits, start bit
    logic [3:0]  left = '0;            // serial bits left
    logic [9:0]  div = '0;

    wire idle = (left == 0);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= W_FRAME; seen <= 1'b0; freeze <= 1'b0; timer <= '0;
            left <= '0; tx <= 1'b1; addr <= '0; div <= '0;
        end else begin
            // serial shifter
            if (!idle) begin
                tx <= sh[0];
                if (div == DIV-1) begin
                    div <= '0; sh <= {1'b1, sh[9:1]}; left <= left - 1'b1;
                end else div <= div + 1'b1;
            end else tx <= 1'b1;

            case (state)
            W_FRAME: begin                 // boundary, one whole new frame, boundary
                freeze <= 1'b0;
                addr   <= '0;
                timer  <= timer + 1'b1;
                if (frame_end) seen <= 1'b1;
                if ((frame_end && seen) || timer == TIMEOUT) begin
                    freeze <= 1'b1; seen <= 1'b0; timer <= '0; state <= W_MARK;
                end
            end
            W_MARK:   if (idle) begin sh <= {1'b1, 8'hFF, 1'b0}; left <= 4'd10; state <= W_STATUS; end
            W_STATUS: if (idle) begin sh <= {1'b1, 2'b00, status, 1'b0}; left <= 4'd10; state <= W_PIXELS; end
            W_PIXELS: if (idle) begin
                sh   <= {1'b1, (data == 8'hFF) ? 8'hFE : data, 1'b0};
                left <= 4'd10;
                if (addr == 17'd76799) state <= W_FRAME;
                else addr <= addr + 1'b1;
            end
            endcase
        end
    end
endmodule

// Resets the camera, then sends the register table over SCCB (I2C-like, write only)
module cam_config #(parameter MS = 100_000, parameter Q = 250) (
    input  logic clk,
    input  logic rst,
    input  logic colorbar,
    output logic  cam_reset,
    output logic  sioc,
    inout  wire siod,
    output logic  done,
    output logic  ack_ok
);
    localparam LAST = 6'd39;
    typedef enum logic [2:0] {
        S_LOW, S_WAIT, S_LOAD, S_START, S_BIT, S_STOP, S_NEXT, S_DONE
    } state_t;

    state_t      state = S_LOW;
    logic [21:0] timer = 0;
    logic [5:0]  idx   = 0;
    logic [15:0] rom;
    logic [26:0] sh;                    // 3 x (8 data bits + 1 ACK bit)
    logic [4:0]  bitn;
    logic [1:0]  phase;
    logic [9:0]  qcnt;
    logic        sda  = 1'b1;
    logic        bar  = 1'b0;

    // The ACK bit is the 9th of each byte: let go of the wire so the camera can pull it low
    wire ack_bit = (state == S_BIT) && (bitn == 8 || bitn == 17 || bitn == 26);
    assign siod  = ack_bit ? 1'bz : sda;
    wire siod_s;
    sync2 #(1) u_sd (.clk(clk), .d(siod), .q(siod_s));

    always_comb case (idx)
        6'd0:  rom = 16'h12_80;       // COM7: reset all registers
        6'd1:  rom = 16'h12_00;       // COM7: VGA, YUV
        6'd2:  rom = 16'h11_01;       // CLKRC: 25 MHz / 2 -> PCLK 12.5 MHz, 15 frames/s
        6'd3:  rom = 16'h3A_04;       // TSLB: byte order Y U Y V
        6'd4:  rom = 16'h3D_C0;       // COM13: gamma on
        6'd5:  rom = 16'h40_C0;       // COM15: full range 00..FF
        6'd6:  rom = 16'h0C_00;       // COM3: no scaling
        6'd7:  rom = 16'h3E_00;       // COM14: no PCLK divider
        6'd8:  rom = 16'h8C_00;       // RGB444 off
        6'd9:  rom = 16'h17_13;       // HSTART
        6'd10: rom = 16'h18_01;       // HSTOP
        6'd11: rom = 16'h32_B6;       // HREF
        6'd12: rom = 16'h19_02;       // VSTART
        6'd13: rom = 16'h1A_7A;       // VSTOP
        6'd14: rom = 16'h03_0A;       // VREF
        6'd15: rom = 16'h15_00;       // COM10: normal sync polarity
        6'd16: rom = 16'h7A_20;       // gamma curve
        6'd17: rom = 16'h7B_10;
        6'd18: rom = 16'h7C_1E;
        6'd19: rom = 16'h7D_35;
        6'd20: rom = 16'h7E_5A;
        6'd21: rom = 16'h7F_69;
        6'd22: rom = 16'h80_76;
        6'd23: rom = 16'h81_80;
        6'd24: rom = 16'h82_88;
        6'd25: rom = 16'h83_8F;
        6'd26: rom = 16'h84_96;
        6'd27: rom = 16'h85_A3;
        6'd28: rom = 16'h86_AF;
        6'd29: rom = 16'h87_C4;
        6'd30: rom = 16'h88_D7;
        6'd31: rom = 16'h89_E8;
        6'd32: rom = 16'h14_18;       // COM9: automatic gain limit 4x
        6'd33: rom = 16'h24_95;       // auto exposure: upper limit
        6'd34: rom = 16'h25_33;       // auto exposure: lower limit
        6'd35: rom = 16'h26_E3;       // auto exposure: fast region
        6'd36: rom = 16'h0F_4B;       // COM6
        6'd37: rom = 16'h16_02;
        6'd38: rom = 16'h13_E7;       // COM8: auto gain, exposure, white balance on
        default: rom = {8'h42, 4'h0, bar, 3'h0}; // COM17: camera colour bars on/off
    endcase

    wire q_end = (qcnt == Q-1);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= S_LOW; timer <= 0; idx <= 0; cam_reset <= 1'b0;
            sioc <= 1'b1; sda <= 1'b1; done <= 1'b0; ack_ok <= 1'b0;
            qcnt <= 0; phase <= 0; bitn <= 0; bar <= colorbar;
        end else begin
            qcnt <= q_end ? 0 : qcnt + 1'b1;
            case (state)
            S_LOW: begin                       // hold the camera in reset for 10 ms
                cam_reset <= 1'b0; sioc <= 1'b1; sda <= 1'b1;
                done <= 1'b0; idx <= 0; bar <= colorbar;
                timer <= timer + 1'b1;
                if (timer == 10*MS) begin timer <= 0; cam_reset <= 1'b1; ack_ok <= 1'b1; state <= S_WAIT; end
            end
            S_WAIT: begin                      // 10 ms for the camera to wake up
                timer <= timer + 1'b1;
                if (timer == 10*MS) begin timer <= 0; state <= S_LOAD; end
            end
            S_LOAD: begin
                sh <= {8'h42, 1'b1, rom[15:8], 1'b1, rom[7:0], 1'b1};
                bitn <= 0; phase <= 0; qcnt <= 0; state <= S_START;
            end
            S_START: if (q_end) begin          // SIOD falls while SIOC is high
                phase <= phase + 1'b1;
                if (phase == 0) sda  <= 1'b0;
                if (phase == 2) sioc <= 1'b0;
                if (phase == 3) begin sda <= sh[26]; state <= S_BIT; end
            end
            S_BIT: if (q_end) begin            // low, high, high, low
                phase <= phase + 1'b1;
                if (phase == 0) sioc <= 1'b1;
                if (phase == 1 && ack_bit && siod_s) ack_ok <= 1'b0;
                if (phase == 2) sioc <= 1'b0;
                if (phase == 3) begin
                    sh <= {sh[25:0], 1'b0};
                    if (bitn == 26) begin sda <= 1'b0; state <= S_STOP; end
                    else begin sda <= sh[25]; bitn <= bitn + 1'b1; end
                end
            end
            S_STOP: if (q_end) begin           // SIOD rises while SIOC is high
                phase <= phase + 1'b1;
                if (phase == 0) sioc <= 1'b1;
                if (phase == 1) sda  <= 1'b1;
                if (phase == 3) begin timer <= 0; state <= S_NEXT; end
            end
            S_NEXT: begin                      // 5 ms after the soft reset, else a short gap
                timer <= timer + 1'b1;
                if (timer == ((idx == 0) ? 5*MS : 4*Q)) begin
                    timer <= 0;
                    if (idx == LAST) state <= S_DONE;
                    else begin idx <= idx + 1'b1; state <= S_LOAD; end
                end
            end
            S_DONE: done <= 1'b1;
            endcase
        end
    end
endmodule

// Samples the camera bus with the 100 MHz clock (PCLK is only 12.5 MHz, so PCLK
// is treated as data and needs no clock-capable pin). Keeps every 2nd pixel and line.
//
// Protection against noise on the jumper wires. One extra or missing PCLK edge
// makes a whole line store colour bytes (about 128 = grey) instead of brightness:
//   1. PCLK must be stable for 2 clocks, and edges closer than 60 ns are ignored.
//   2. HREF must be low for 3 bytes before a line counts as finished; very short
//      lines are ignored. VSYNC must be high for 4 bytes.
//   3. Each line first goes into a small line buffer. It is copied to the picture
//      only if its byte count is right. If a line is bad (or completely mid-grey),
//      the next camera line, which is normally skipped, is used instead. If that
//      one is bad too, the picture keeps this line from the previous frame.
module cam_capture #(parameter MS = 100_000) (
    input  logic        clk,
    input  logic        rst,
    input  logic        swap,
    input  logic        freeze,
    input  logic        mirror,              // flip left-right
    input  logic        flip,                // flip up-down
    input  logic [7:0]  d,
    input  logic        pclk,
    input  logic        vsync,
    input  logic        href,
    output logic        frame_end,
    output logic        we,
    output logic [16:0] addr,
    output logic [7:0]  y,
    output logic        pclk_alive = 1'b0,
    output logic        frame_blink,
    output logic        lines_ok = 1'b0,
    output logic        bytes_ok = 1'b0,
    output logic        glitch               // on for 0.2 s after a line with a wrong byte count
);
    wire [7:0] d_s;
    wire       pclk_s, vsync_s, href_s;
    sync2 #(11) u_sync (.clk(clk), .d({d, pclk, vsync, href}),
                        .q({d_s, pclk_s, vsync_s, href_s}));

    // ---------------- 1. clean PCLK edge ----------------
    logic       pclk_d = 0, level = 0;
    logic [2:0] since = 0;                  // clocks since the last accepted edge (stops at 7)
    logic [7:0] d_d;                        // data, HREF, VSYNC from one clock ago:
    logic       vs_r, hr_r;                 //   the same moment as the first high PCLK
    wire        sample = pclk_s & pclk_d & ~level & (since >= 5);

    always_ff @(posedge clk) begin
        pclk_d <= pclk_s;
        d_d    <= d_s;
        vs_r   <= vsync_s;
        hr_r   <= href_s;
        if (sample) begin
            level <= 1'b1;
            since <= 0;
        end else begin
            if (~pclk_s & ~pclk_d) level <= 1'b0;
            if (since != 7) since <= since + 1'b1;
        end
    end

    // ---------------- position in the picture ----------------
    logic        in_line = 0;
    logic [1:0]  low = 0;                   // HREF-low bytes seen in a row
    logic [2:0]  vcnt = 0;                  // VSYNC-high bytes seen in a row
    logic [11:0] bytes = 0;                 // byte number inside the line
    logic [9:0]  line = 0;                  // line number inside the frame
    logic        redo = 0;                  // the even line was bad: use this odd one instead
    logic        varied = 0;                // some stored pixel was not mid-grey
    logic        hold = 0;
    logic [3:0]  frames = 0;
    logic [19:0] idle = 0;
    logic [24:0] show = 0;

    wire [10:0] px   = bytes[11:1];
    wire [7:0]  row  = line[8:1];
    wire        pick = (bytes[0] == swap) && !px[0] && (px < 640) && (line < 480);
    wire        keep = pick && (!line[0] || redo);
    wire [11:0] total = bytes - 12'd2;      // two of the three HREF-low bytes were counted
    wire        count_ok = (total == 1280);

    // ---------------- line buffer and copy to the picture ----------------
    logic [7:0]  lbuf [0:511];
    logic [7:0]  lq;
    logic        copying = 0, copy_d = 0;
    logic [8:0]  cx = 0;                    // column being copied
    logic [7:0]  crow = 0;                  // row being copied
    logic [16:0] caddr_d = 0;
    wire         put = sample && keep && (hr_r || in_line);
    always_ff @(posedge clk) begin
        if (put) lbuf[px[9:1]] <= d_d;
        lq <= lbuf[cx];
    end
    assign we   = copy_d;
    assign addr = caddr_d;
    assign y    = lq;
    assign frame_blink = frames[3];
    assign glitch      = (show != 0);

    always_ff @(posedge clk) begin
        frame_end <= 1'b0;
        // the copy takes 320 clocks; the gap between two lines is about 2300 clocks
        copy_d  <= copying;
        caddr_d <= {1'b0, crow, 8'd0} + {3'b000, crow, 6'd0} + (mirror ? 9'd319 - cx : cx);   // row*320 + column
        if (copying) begin
            cx <= cx + 1'b1;
            if (cx == 319) copying <= 1'b0;
        end
        if (rst) begin
            in_line <= 0; low <= 0; vcnt <= 0; bytes <= 0; line <= 0; redo <= 0; varied <= 0;
            hold <= 0; frames <= 0; idle <= 0; show <= 0; copying <= 0; copy_d <= 0;
            pclk_alive <= 0; lines_ok <= 0; bytes_ok <= 0;
        end else begin
            if (show != 0) show <= show - 1'b1;
            // no PCLK edge for 1 ms -> led2 off
            if (sample)            begin idle <= 0; pclk_alive <= 1'b1; end
            else if (idle == MS)   pclk_alive <= 1'b0;
            else                   idle <= idle + 1'b1;

            if (sample) begin
                if (!vs_r)          vcnt <= 0;
                else if (vcnt != 4) vcnt <= vcnt + 1'b1;

                if (vs_r && vcnt == 3) begin   // ---- end of a frame
                    lines_ok  <= (line == 480);
                    frames    <= frames + 1'b1;
                    frame_end <= 1'b1;
                    hold      <= freeze;
                    line <= 0; bytes <= 0; low <= 0; in_line <= 0; redo <= 0;
                end else if (vcnt == 4) begin  // ---- inside VSYNC
                    hold  <= freeze;
                end else if (hr_r || in_line) begin
                    if (!in_line) varied <= 1'b0;
                    in_line <= 1'b1;
                    bytes   <= bytes + 1'b1;
                    low     <= hr_r ? 2'd0 : low + 1'b1;
                    if (keep && (d_d < 8'd116 || d_d > 8'd140)) varied <= 1'b1;
                    if (!hr_r && low == 2) begin   // ---- end of a line
                        in_line <= 1'b0;
                        low     <= 0;
                        bytes   <= 0;
                        if (total > 640) begin     // shorter ones are noise
                            bytes_ok <= count_ok;
                            if (!count_ok) show <= 200*MS;
                            redo <= !line[0] && (!count_ok || !varied);
                            if (!hold && line < 480 && count_ok && (line[0] ? redo : varied)) begin
                                copying <= 1'b1;
                                cx      <= 0;
                                crow    <= flip ? 8'd239 - row : row;
                            end
                            line <= line + 1'b1;
                        end
                    end
                end
            end
        end
    end
endmodule

// 640 x 480 @ 60 Hz. Each stored pixel is shown as a 2 x 2 block.
module vga_view (
    input  logic        clk,
    input  logic        rst,
    input  logic        tick,
    input  logic        bars,
    output logic  [16:0] raddr,
    input  logic [7:0]  rdata,
    output logic  [3:0]  r,
    output logic  [3:0]  g,
    output logic  [3:0]  b,
    output logic         hs,
    output logic         vs
);
    logic [9:0] h = 0, v = 0;
    wire      active = (h < 640) && (v < 480);

    always_ff @(posedge clk) begin
        raddr <= {1'b0, v[8:1], 8'd0} + {3'b000, v[8:1], 6'd0} + h[9:1];
        if (rst) begin
            h <= 0; v <= 0; hs <= 1; vs <= 1; r <= 0; g <= 0; b <= 0;
        end else if (tick) begin
            if (h == 799) begin h <= 0; v <= (v == 524) ? 0 : v + 1'b1; end
            else h <= h + 1'b1;
            hs <= ~(h >= 656 && h < 752);
            vs <= ~(v >= 490 && v < 492);
            if (!active)   {r, g, b} <= 12'h000;
            else if (bars) {r, g, b} <= {{4{h[7]}}, {4{h[8]}}, {4{h[6]}}};
            else           {r, g, b} <= {3{rdata[7:4]}};
        end
    end
endmodule
