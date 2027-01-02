module vtx_ring_buffer #(
    parameter NUM_BANKS   = 8,   // 링버퍼 뱅크 수 (2의 거듭제곱)
    parameter BANK_DEPTH  = 64,  // 뱅크당 깊이 (정점 최대 63개, 삼각형 쌍 최대 63개)
    parameter CH0_WIDTH   = 36,  // Ch0 (X, Y, clip_flag): {3'b0, clip, y[15:0], x[15:0]}
    parameter CH1_WIDTH   = 32,  // Ch1 (U, V):            {v[15:0], u[15:0]}
    parameter CH2_WIDTH   = 18,  // Ch2 (1/Z):             inv_z[17:0]
    parameter CH3_WIDTH   = 36,  // Ch3 (tri_idx):         {tri1[17:0], tri0[17:0]} (6b x 6)

    // 파생 파라미터
    parameter BANK_W      = $clog2(NUM_BANKS),      // 3비트 (뱅크 0~7)
    parameter ENTRY_W     = $clog2(BANK_DEPTH),     // 6비트 (오프셋 0~63)
    parameter BRAM_DEPTH  = NUM_BANKS * BANK_DEPTH  // 512
) (
    input clk,
    input reset,

    // ---------------------------------------------------------
    // Ring Buffer 제어 및 상태
    // ---------------------------------------------------------
    input  write_done_0, // Ch0 마지막 데이터 쓰기 시 1클럭 펄스 -> wr_ptr_0_ff 증가 (공정 2 완료)
    input  write_done_1, // Ch1 마지막 데이터 쓰기 시 1클럭 펄스 -> wr_ptr_1_ff 증가 (DMA 완료)
    input  write_done_2, // Ch2 마지막 데이터 쓰기 시 1클럭 펄스 -> wr_ptr_2_ff 증가 (공정 2 완료)
    input  write_done_3, // Ch3 마지막 데이터 쓰기 시 1클럭 펄스 -> wr_ptr_3_ff 증가 (DMA 완료)

    input  read_done,    // Setup이 현재 rd_ptr_ff 서브메시 읽기를 끝냈을 때 1클럭 펄스 -> rd_ptr_ff 증가

    output submesh_ready, // rd_ptr_ff 뱅크에 4개 채널이 모두 준비되면 1 (Setup 시작 가능)
    output ring_full,     // Ch1/Ch3 모두 8뱅크가 가득 차면 1 (m_axi_rready = !ring_full 연동)

    // 디버그/외부 모니터링용 포인터 (MSB 1비트는 wrap-around 구분용)
    output [BANK_W:0] wr_ptr_0,
    output [BANK_W:0] wr_ptr_1,
    output [BANK_W:0] wr_ptr_2,
    output [BANK_W:0] wr_ptr_3,
    output [BANK_W:0] rd_ptr,

    // ---------------------------------------------------------
    // Write 채널 (4개 독립, 내부 주소 = {wr_ptr_x_ff[BANK_W-1:0], addr_wx})
    // ---------------------------------------------------------
    input                 we_w0,
    input [ENTRY_W-1:0]   addr_w0,
    input [CH0_WIDTH-1:0] din_w0,

    input                 we_w1,
    input [ENTRY_W-1:0]   addr_w1,
    input [CH1_WIDTH-1:0] din_w1,

    input                 we_w2,
    input [ENTRY_W-1:0]   addr_w2,
    input [CH2_WIDTH-1:0] din_w2,

    input                 we_w3,
    input [ENTRY_W-1:0]   addr_w3,
    input [CH3_WIDTH-1:0] din_w3,

    // ---------------------------------------------------------
    // Read 채널 (전 채널 BRAM OUT_REG=1 -> 2클럭 지연 통일)
    // 내부 주소 = {rd_ptr_ff[BANK_W-1:0], addr_rx}
    // ---------------------------------------------------------
    // Read Channel 0: X, Y, clip_flag (1W3R)
    input                  re_r0_port0,
    input  [ENTRY_W-1:0]   addr_r0_port0,
    output [CH0_WIDTH-1:0] dout_r0_port0,

    input                  re_r0_port1,
    input  [ENTRY_W-1:0]   addr_r0_port1,
    output [CH0_WIDTH-1:0] dout_r0_port1,

    input                  re_r0_port2,
    input  [ENTRY_W-1:0]   addr_r0_port2,
    output [CH0_WIDTH-1:0] dout_r0_port2,

    // Read Channel 1: U, V (1W3R)
    input                  re_r1_port0,
    input  [ENTRY_W-1:0]   addr_r1_port0,
    output [CH1_WIDTH-1:0] dout_r1_port0,

    input                  re_r1_port1,
    input  [ENTRY_W-1:0]   addr_r1_port1,
    output [CH1_WIDTH-1:0] dout_r1_port1,

    input                  re_r1_port2,
    input  [ENTRY_W-1:0]   addr_r1_port2,
    output [CH1_WIDTH-1:0] dout_r1_port2,

    // Read Channel 2: 1/Z (1W3R)
    input                  re_r2_port0,
    input  [ENTRY_W-1:0]   addr_r2_port0,
    output [CH2_WIDTH-1:0] dout_r2_port0,

    input                  re_r2_port1,
    input  [ENTRY_W-1:0]   addr_r2_port1,
    output [CH2_WIDTH-1:0] dout_r2_port1,

    input                  re_r2_port2,
    input  [ENTRY_W-1:0]   addr_r2_port2,
    output [CH2_WIDTH-1:0] dout_r2_port2,

    // Read Channel 3: Triangle Indices (1W1R, 1회에 삼각형 2개 출력)
    input                  re_r3,
    input  [ENTRY_W-1:0]   addr_r3,
    output [CH3_WIDTH-1:0] dout_r3
);

// ---------------------------------------------------------
// 링버퍼 포인터 플립플롭 (_ff)
// ---------------------------------------------------------
reg [BANK_W:0] wr_ptr_0_ff;
reg [BANK_W:0] wr_ptr_1_ff;
reg [BANK_W:0] wr_ptr_2_ff;
reg [BANK_W:0] wr_ptr_3_ff;
reg [BANK_W:0] rd_ptr_ff;

assign wr_ptr_0 = wr_ptr_0_ff;
assign wr_ptr_1 = wr_ptr_1_ff;
assign wr_ptr_2 = wr_ptr_2_ff;
assign wr_ptr_3 = wr_ptr_3_ff;
assign rd_ptr   = rd_ptr_ff;

always @(posedge clk) begin
    if (reset) begin
        wr_ptr_0_ff <= 0;
        wr_ptr_1_ff <= 0;
        wr_ptr_2_ff <= 0;
        wr_ptr_3_ff <= 0;
        rd_ptr_ff   <= 0;
    end else begin
        if (write_done_0) wr_ptr_0_ff <= wr_ptr_0_ff + 1'b1;
        if (write_done_1) wr_ptr_1_ff <= wr_ptr_1_ff + 1'b1;
        if (write_done_2) wr_ptr_2_ff <= wr_ptr_2_ff + 1'b1;
        if (write_done_3) wr_ptr_3_ff <= wr_ptr_3_ff + 1'b1;
        if (read_done)    rd_ptr_ff   <= rd_ptr_ff   + 1'b1;
    end
end

// ---------------------------------------------------------
// 상태 플래그 및 주소 조합회로 (_comb)
// ---------------------------------------------------------
assign submesh_ready = (wr_ptr_0_ff != rd_ptr_ff) &&
                       (wr_ptr_1_ff != rd_ptr_ff) &&
                       (wr_ptr_2_ff != rd_ptr_ff) &&
                       (wr_ptr_3_ff != rd_ptr_ff);

// 마지막 홀수 Beat(Beat 127, Ch3)까지 다 들어온 직후에 full이 뜨도록 && 사용
wire ch1_full_comb = (wr_ptr_1_ff[BANK_W-1:0] == rd_ptr_ff[BANK_W-1:0]) && (wr_ptr_1_ff[BANK_W] != rd_ptr_ff[BANK_W]);
wire ch3_full_comb = (wr_ptr_3_ff[BANK_W-1:0] == rd_ptr_ff[BANK_W-1:0]) && (wr_ptr_3_ff[BANK_W] != rd_ptr_ff[BANK_W]);
assign ring_full   = ch1_full_comb && ch3_full_comb;

wire [BANK_W+ENTRY_W-1:0] w_ad_0_comb = {wr_ptr_0_ff[BANK_W-1:0], addr_w0};
wire [BANK_W+ENTRY_W-1:0] w_ad_1_comb = {wr_ptr_1_ff[BANK_W-1:0], addr_w1};
wire [BANK_W+ENTRY_W-1:0] w_ad_2_comb = {wr_ptr_2_ff[BANK_W-1:0], addr_w2};
wire [BANK_W+ENTRY_W-1:0] w_ad_3_comb = {wr_ptr_3_ff[BANK_W-1:0], addr_w3};

wire [35:0] din_w1_pad_comb = {{(36-CH1_WIDTH){1'b0}}, din_w1};
wire [35:0] b1_ram1_r_data_comb, b2_ram1_r_data_comb, b3_ram1_r_data_comb;

assign dout_r1_port0 = b1_ram1_r_data_comb[CH1_WIDTH-1:0];
assign dout_r1_port1 = b2_ram1_r_data_comb[CH1_WIDTH-1:0];
assign dout_r1_port2 = b3_ram1_r_data_comb[CH1_WIDTH-1:0];

// ---------------------------------------------------------
// BRAM 1: Ch0(X,Y,clip) Port 0 + Ch1(U,V) Port 0
// ---------------------------------------------------------
wire [BANK_W+ENTRY_W-1:0] b1_ram0_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r0_port0};
wire [BANK_W+ENTRY_W-1:0] b1_ram1_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r1_port0};

dual_18kb_brams #(
    .DATA_WIDTH (36),
    .DATA_DEPTH (BRAM_DEPTH),
    .OUT_REG    (1)
) bram1 (
    .clk        (clk),
    .we_0       (we_w0),
    .addr_w_0   (w_ad_0_comb),
    .din_0      (din_w0),
    .re_0       (re_r0_port0),
    .addr_r_0   (b1_ram0_r_ad_comb),
    .dout_0     (dout_r0_port0),
    .we_1       (we_w1),
    .addr_w_1   (w_ad_1_comb),
    .din_1      (din_w1_pad_comb),
    .re_1       (re_r1_port0),
    .addr_r_1   (b1_ram1_r_ad_comb),
    .dout_1     (b1_ram1_r_data_comb)
);

// ---------------------------------------------------------
// BRAM 2: Ch0(X,Y,clip) Port 1 + Ch1(U,V) Port 1
// ---------------------------------------------------------
wire [BANK_W+ENTRY_W-1:0] b2_ram0_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r0_port1};
wire [BANK_W+ENTRY_W-1:0] b2_ram1_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r1_port1};

dual_18kb_brams #(
    .DATA_WIDTH (36),
    .DATA_DEPTH (BRAM_DEPTH),
    .OUT_REG    (1)
) bram2 (
    .clk        (clk),
    .we_0       (we_w0),
    .addr_w_0   (w_ad_0_comb),
    .din_0      (din_w0),
    .re_0       (re_r0_port1),
    .addr_r_0   (b2_ram0_r_ad_comb),
    .dout_0     (dout_r0_port1),
    .we_1       (we_w1),
    .addr_w_1   (w_ad_1_comb),
    .din_1      (din_w1_pad_comb),
    .re_1       (re_r1_port1),
    .addr_r_1   (b2_ram1_r_ad_comb),
    .dout_1     (b2_ram1_r_data_comb)
);

// ---------------------------------------------------------
// BRAM 3: Ch0(X,Y,clip) Port 2 + Ch1(U,V) Port 2
// ---------------------------------------------------------
wire [BANK_W+ENTRY_W-1:0] b3_ram0_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r0_port2};
wire [BANK_W+ENTRY_W-1:0] b3_ram1_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r1_port2};

dual_18kb_brams #(
    .DATA_WIDTH (36),
    .DATA_DEPTH (BRAM_DEPTH),
    .OUT_REG    (1)
) bram3 (
    .clk        (clk),
    .we_0       (we_w0),
    .addr_w_0   (w_ad_0_comb),
    .din_0      (din_w0),
    .re_0       (re_r0_port2),
    .addr_r_0   (b3_ram0_r_ad_comb),
    .dout_0     (dout_r0_port2),
    .we_1       (we_w1),
    .addr_w_1   (w_ad_1_comb),
    .din_1      (din_w1_pad_comb),
    .re_1       (re_r1_port2),
    .addr_r_1   (b3_ram1_r_ad_comb),
    .dout_1     (b3_ram1_r_data_comb)
);

// ---------------------------------------------------------
// BRAM 4: Ch2(1/Z) Port 0 + Ch2(1/Z) Port 1
// ---------------------------------------------------------
wire [BANK_W+ENTRY_W-1:0] b4_ram0_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r2_port0};
wire [BANK_W+ENTRY_W-1:0] b4_ram1_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r2_port1};

dual_18kb_brams #(
    .DATA_WIDTH (CH2_WIDTH),
    .DATA_DEPTH (BRAM_DEPTH),
    .OUT_REG    (1)
) bram4 (
    .clk        (clk),
    .we_0       (we_w2),
    .addr_w_0   (w_ad_2_comb),
    .din_0      (din_w2),
    .re_0       (re_r2_port0),
    .addr_r_0   (b4_ram0_r_ad_comb),
    .dout_0     (dout_r2_port0),
    .we_1       (we_w2),
    .addr_w_1   (w_ad_2_comb),
    .din_1      (din_w2),
    .re_1       (re_r2_port1),
    .addr_r_1   (b4_ram1_r_ad_comb),
    .dout_1     (dout_r2_port1)
);

// ---------------------------------------------------------
// BRAM 5: Ch2(1/Z) Port 2 + Ch3(tri_idx)
// (ram0 상위 미사용 18비트는 합성 시 Vivado가 자동으로 제거)
// ---------------------------------------------------------
wire [BANK_W+ENTRY_W-1:0] b5_ram0_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r2_port2};
wire [BANK_W+ENTRY_W-1:0] b5_ram1_r_ad_comb = {rd_ptr_ff[BANK_W-1:0], addr_r3};
wire [35:0] din_w2_pad_comb = {{(36-CH2_WIDTH){1'b0}}, din_w2};
wire [35:0] b5_ram0_r_data_comb;

assign dout_r2_port2 = b5_ram0_r_data_comb[CH2_WIDTH-1:0];

dual_18kb_brams #(
    .DATA_WIDTH (36),
    .DATA_DEPTH (BRAM_DEPTH),
    .OUT_REG    (1)
) bram5 (
    .clk        (clk),
    .we_0       (we_w2),
    .addr_w_0   (w_ad_2_comb),
    .din_0      (din_w2_pad_comb),
    .re_0       (re_r2_port2),
    .addr_r_0   (b5_ram0_r_ad_comb),
    .dout_0     (b5_ram0_r_data_comb),
    .we_1       (we_w3),
    .addr_w_1   (w_ad_3_comb),
    .din_1      (din_w3),
    .re_1       (re_r3),
    .addr_r_1   (b5_ram1_r_ad_comb),
    .dout_1     (dout_r3)
);

endmodule