module GP_reg_file ( //
    input  wire        clk,
    input  wire        reset,

    // [AXI4-Lite Slave 포트 연결부] (CPU -> GP 포트, 32-bit)
    // AW (Write Address) 채널: CPU가 쓸 레지스터 주소를 보냄
    input  wire [7:0]  axi_aw_addr,
    input  wire        axi_aw_valid,
    output reg         axi_aw_ready,

    // W (Write Data) 채널: CPU가 쓸 32비트 데이터를 보냄
    input  wire [31:0] axi_w_data,
    input  wire [3:0]  axi_w_strb,     // 바이트 단위 쓰기 마스크 (필요시 사용)
    input  wire        axi_w_valid,
    output reg         axi_w_ready,

    // B (Write Response) 채널: 쓰기 완료 응답을 CPU로 보냄
    output wire  [1:0]  axi_b_resp,     // 2'b00 = OKAY
    output reg         axi_b_valid,
    input  wire        axi_b_ready,

    // AR (Read Address) 채널: CPU가 읽을 레지스터 주소를 보냄
    input  wire [7:0]  axi_ar_addr,
    input  wire        axi_ar_valid,
    output reg         axi_ar_ready,

    // R (Read Data) 채널: 레지스터 값(Busy, Current Addr 등)을 CPU로 보냄
    output reg  [31:0] axi_r_data,
    output wire  [1:0]  axi_r_resp,     // 2'b00 = OKAY
    output reg         axi_r_valid,
    input  wire        axi_r_ready,

    // [하위 모듈로 나가는 제어 출력]
    output reg  [31:0] reg_fb_base,       // 0x04
    output reg  [31:0] reg_submesh_base,  // 0x08
    output reg  [31:0] reg_texture_base,  // 0x0C
    output reg  [31:0] reg_cmd_base,      // 0x10
    output reg         cmd_start_pulse,   // 0x14 (1클럭 트리거 펄스)

    // [하위 모듈에서 들어오는 상태 입력], gpu_busy, current_cmd_addr는 외부 모듈에서 레지스터 출력이어야 함!! 
    input  wire        gpu_busy,          // 0x00[31]
    input  wire [31:0] current_cmd_addr   // 0x18
);

localparam [5:0] ADDR_CTRL_STATUS   = 6'h00; // 0x00
localparam [5:0] ADDR_FB_BASE       = 6'h01; // 0x04
localparam [5:0] ADDR_SUBMESH_BASE  = 6'h02; // 0x08
localparam [5:0] ADDR_TEXTURE_BASE  = 6'h03; // 0x0C
localparam [5:0] ADDR_CMD_BASE      = 6'h04; // 0x10
localparam [5:0] ADDR_CMD_TRIGGER   = 6'h05; // 0x14
localparam [5:0] ADDR_CURR_CMD_ADDR = 6'h06; // 0x18

// 응답은 항상 OKAY (2'b00)
assign axi_b_resp = 2'b00;
assign axi_r_resp = 2'b00;

wire w_double_valid_comb = axi_aw_valid && axi_w_valid; //쓰기 주소와 쓰기 데이터가 같이 오면 1임. 둘 중 하나만 오면 기다림.
wire w_handshake_comb = w_double_valid_comb && axi_aw_ready && axi_w_ready;
wire w_resp_handshake_comb = axi_b_ready && axi_b_valid; //쓰기 응답 handshake 완료되면 1를 출력.

wire r_ad_handshake_comb = axi_ar_valid && axi_ar_ready;
wire r_handshake_comb = axi_r_valid && axi_r_ready;

always @(posedge clk) begin
    if(reset) begin
        axi_aw_ready <= 0;
        axi_w_ready <= 0;
        axi_b_valid <= 0;
        axi_ar_ready <= 0;
        //axi_r_data <= 0; 밑의 always 문에서 설정예정
        axi_r_valid <= 0;
    end
    else begin
        axi_aw_ready <= 0; //기본값을 0으로 설정.
        axi_w_ready <= 0; //밑의 조건문 해당 안되면 0으로 설정

        axi_ar_ready <= 1'b0; // 기본값 0

        if(axi_ar_valid && ~r_ad_handshake_comb && ~axi_r_valid) begin
            axi_ar_ready <= 1'b1;
        end

        if(r_ad_handshake_comb) begin
            axi_r_valid <= 1'b1;
        end
        else if (r_handshake_comb) begin
            axi_r_valid <= 1'b0;
        end

        if(w_double_valid_comb && ~w_handshake_comb && ~axi_b_valid) begin
            axi_aw_ready <= 1;
            axi_w_ready <= 1;
        end 

        if(w_handshake_comb) begin
            axi_b_valid <= 1;
        end

        if(w_resp_handshake_comb) begin
            axi_b_valid <= 0;
        end
    end
end

integer  b;

always @(posedge clk) begin
    if (reset) begin
        axi_r_data       <= 32'd0;

        reg_fb_base      <= 32'd0;
        reg_cmd_base     <= 32'd0;
        reg_submesh_base <= 32'd0;
        reg_texture_base <= 32'd0;
        cmd_start_pulse  <= 1'b0;
    end else begin
        // 1클럭 트리거 펄스는 매 클럭 0으로 복귀
        cmd_start_pulse <= 1'b0;

        // 레지스터 읽기 (AR 핸드셰이크 시점에 데이터 래치)
        if (r_ad_handshake_comb) begin
            case (axi_ar_addr[7:2])
                ADDR_CTRL_STATUS:   axi_r_data <= {gpu_busy, 30'd0, 1'b0};
                ADDR_FB_BASE:       axi_r_data <= reg_fb_base;
                ADDR_SUBMESH_BASE:  axi_r_data <= reg_submesh_base;
                ADDR_TEXTURE_BASE:  axi_r_data <= reg_texture_base;
                ADDR_CMD_BASE:      axi_r_data <= reg_cmd_base;
                ADDR_CURR_CMD_ADDR: axi_r_data <= current_cmd_addr;
                default:            axi_r_data <= 32'd0;
            endcase
        end

        // 레지스터 쓰기 (AW/W 핸드셰이크 시점에 값 갱신)
        if (w_handshake_comb) begin
            case (axi_aw_addr[7:2])
                ADDR_CTRL_STATUS: begin
                end
                ADDR_FB_BASE: begin
                    for (b = 0; b < 4; b = b + 1)
                        if (axi_w_strb[b]) reg_fb_base[b*8 +: 8] <= axi_w_data[b*8 +: 8];
                end
                ADDR_SUBMESH_BASE: begin
                    for (b = 0; b < 4; b = b + 1)
                        if (axi_w_strb[b]) reg_submesh_base[b*8 +: 8] <= axi_w_data[b*8 +: 8];
                end
                ADDR_TEXTURE_BASE: begin
                    for (b = 0; b < 4; b = b + 1)
                        if (axi_w_strb[b]) reg_texture_base[b*8 +: 8] <= axi_w_data[b*8 +: 8];
                end
                ADDR_CMD_BASE: begin
                    for (b = 0; b < 4; b = b + 1)
                        if (axi_w_strb[b]) reg_cmd_base[b*8 +: 8] <= axi_w_data[b*8 +: 8];
                end
                ADDR_CMD_TRIGGER: begin
                    if (!gpu_busy && axi_w_strb[0] && axi_w_data[0]) cmd_start_pulse <= 1'b1; //0번 비트에 1일 쓸때만 펄스가 1로 설정됨.
                end
                default: ;
            endcase
        end
    end
end



endmodule