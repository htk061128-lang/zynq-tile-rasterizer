module HP_command_reader (
    input wire clk,
    input wire reset,

    input [31:0] reg_cmd_base, //GP_reg_file 모듈로부터 들어오는 DDR3 커멘드 버퍼 base
    input cmd_start_pulse, //GP_reg_file 모듈로 들어오는 start 펄스


    // [AXI4 HP 포트 연결부] (Read Only, 나머지 쓰기 채널등은 사용하지 않음.)
    // AR (Address Read) 채널: DDR3에 주소를 던지는 채널
    output reg [31:0] axi_ar_addr,   // 읽기 시작 주소
    output reg [7:0] axi_ar_len,    // 버스트 길이: 127 (128번 연속으로 읽겠다는 뜻)
    output reg [2:0] axi_ar_size,   // 한 번에 읽는 크기: 3 (2^3 = 8바이트 = 64비트)
    output reg [1:0] axi_ar_burst,  // 버스트 타입: 1 (INCR, 주소가 자동으로 증가함)
    output reg axi_ar_valid,  // 주소 유효함
    input axi_ar_ready,  // HP포트가 주소 받을 준비 됨

    // R (Read Data) 채널: DDR3에서 64비트씩 데이터가 들어오는 채널
    input [63:0] axi_r_data,   // DDR3에서 오는 64비트 데이터
    input axi_r_last,   // 128번째 마지막 데이터일 때 1이 들어옴
    input axi_r_valid,  // 데이터 유효함
    output reg axi_r_ready,  // 내가 데이터 받을 준비 됨 (Back-pressure 제어용)

    //오브젝트 행렬, texture_id, 텍스쳐 해상도를 제공하는 인터페이스
    input [7:0] obj_RAM_id, //0 ~ 255사이의 값으로 BRAM의 주소로 변환되어서 사용됨.
    input obj_RAM_ena,
    output reg [15:0] obj_RAM_M00, //obj_RAM_M가 두번째 클럭에 나오고, obj_RAM_T는 세번쨰 클럭에 나옴.(첫번째 클럭은 BRAM 레지스터 지연임.)
    output reg [15:0] obj_RAM_M01,
    output reg [15:0] obj_RAM_M02,
    output reg [15:0] obj_RAM_M10,
    output reg [15:0] obj_RAM_M11,
    output reg [15:0] obj_RAM_M12,
    output reg [15:0] obj_RAM_M20,
    output reg [15:0] obj_RAM_M21,
    output reg [15:0] obj_RAM_M22,
    output reg obj_RAM_M_vld, //ena가 들어오고 두번째 클럭에 1로 설정됨.
    output reg [31:0] obj_RAM_T_x, //obj_RAM_T_x는 두번쨰 클럭에 나옴. 
    output reg [31:0] obj_RAM_T_y,
    output reg [31:0] obj_RAM_T_z,
    output reg obj_RAM_T_vld, //ena가 들어오고 세번째 클럭에 1로 설정됨.



    // Consumer FIFO Interface, HP_submesh_reader 모듈에서 command를 빼갈 수 있는 인터페이스
    output [31:0] c_cmd,
    output c_FrameEnd,
    output c_valid,
    input c_ready,

    // 상태 플래그
    output reg fifo_empty,
    output reg fifo_full

);

generic_bram #(
    .DATA_DEPTH(512),                    // 72 * 512 BRAM 사용.
    .DATA_WIDTH(72),                      // 18비트 데이터 폭
    .BYTE_WIDTH(9),                       // 바이트 분할 단위
    .RAM_MODE("SIMPLE_DUAL"),             // SIMPLE_DUAL 포트 사용. 
    .WRITE_MODE("NO_CHANGE"),             // 저전력 / 고속 권장 모드
    .REG_OUT_A(1), // 출력 레지스터 활성화 (Latency: 2 클럭)
    .REG_OUT_B(1), // 출력 레지스터 활성화 (Latency: 2 클럭)
    .INIT_FILE("") // 초기화 파일
) object_buffer_0 (
        // Port A, WRITE ONLY
    .clk_a       (clk),
    .en_a        (obj_bram0_wen_a), // 쓰기 활성화
    .regce_a     (1'b1), // 출력 파이프라인 레지스터 클럭 인에이블
    .rst_a       (reset), // 동기식 하이 리셋
    .we_a        (8'b11111111), //쓰기 포트이므로 모든 비트 1로 고정함.
    .addr_a      (obj_bram0_ad_a), // [10:0] 정규화된 11비트 주소
    .din_a       (obj_bram0_din_a), // 쓰기 사용 X
    .dout_a      (), //사용하지 않음.

        // Port B, READ ONLY
    .clk_b       (clk),
    .en_b        (obj_bram0_ren_b), //읽기 활성화
    .regce_b     (1'b1),
    .rst_b       (reset),
    .we_b        (8'b0), //읽기 포트이므로 쓰기 사용하지 않음. 
    .addr_b      (obj_bram0_ad_b),
    .din_b       (72'b0), //사용하지 않음.
    .dout_b      (obj_bram0_dout_b)                         
);

generic_bram #(
    .DATA_DEPTH(512),                    // 72 * 512 BRAM 사용.
    .DATA_WIDTH(72),                      // 18비트 데이터 폭
    .BYTE_WIDTH(9),                       // 바이트 분할 단위
    .RAM_MODE("SIMPLE_DUAL"),             // SIMPLE_DUAL 포트 사용. 
    .WRITE_MODE("NO_CHANGE"),             // 저전력 / 고속 권장 모드
    .REG_OUT_A(1), // 출력 레지스터 활성화 (Latency: 2 클럭)
    .REG_OUT_B(1), // 출력 레지스터 활성화 (Latency: 2 클럭)
    .INIT_FILE("") // 초기화 파일
) object_buffer_1 (
        // Port A, WRITE ONLY
    .clk_a       (clk),
    .en_a        (obj_bram1_wen_a), // 쓰기 활성화
    .regce_a     (1'b1), // 출력 파이프라인 레지스터 클럭 인에이블
    .rst_a       (reset), // 동기식 하이 리셋
    .we_a        (8'b11111111), //쓰기 포트이므로 8'b11111111로 고정함.
    .addr_a      (obj_bram1_ad_a), // [10:0] 정규화된 11비트 주소
    .din_a       (obj_bram1_din_a), // 쓰기 사용 X
    .dout_a      (), //사용하지 않음.

        // Port B, READ ONLY
    .clk_b       (clk),
    .en_b        (obj_bram1_ren_b), //읽기 활성화
    .regce_b     (1'b1),
    .rst_b       (reset),
    .we_b        (8'b0), //읽기 포트이므로 쓰기 사용하지 않음. 
    .addr_b      (obj_bram1_ad_b),
    .din_b       (72'b0), //사용하지 않음.
    .dout_b      (obj_bram1_dout_b)                         
);

generic_bram #(
    .DATA_DEPTH(512),                    // 64 * 512 BRAM 사용.
    .DATA_WIDTH(64),                      // 18비트 데이터 폭
    .BYTE_WIDTH(8),                       // 바이트 분할 단위
    .RAM_MODE("SIMPLE_DUAL"),             // SIMPLE_DUAL 포트 사용. 
    .WRITE_MODE("NO_CHANGE"),             // 저전력 / 고속 권장 모드
    .REG_OUT_A(1), // 출력 레지스터 활성화 (Latency: 2 클럭)
    .REG_OUT_B(1), // 출력 레지스터 활성화 (Latency: 2 클럭)
    .INIT_FILE("") // 초기화 파일
) command_buffer (
        // Port A, WRITE ONLY
    .clk_a       (clk),
    .en_a        (cmd_bram_wen_a), // 쓰기 활성화
    .regce_a     (1'b1), // 출력 파이프라인 레지스터 클럭 인에이블
    .rst_a       (reset), // 동기식 하이 리셋
    .we_a        (8'b11111111), //쓰기 포트이므로 8'b11111111로 고정함.
    .addr_a      (cmd_bram_ad_a), // [10:0] 정규화된 11비트 주소
    .din_a       (cmd_bram_din_a), // 쓰기 사용 X
    .dout_a      (), //사용하지 않음.

        // Port B, READ ONLY
    .clk_b       (clk),
    .en_b        (cmd_bram_ren_b), //읽기 활성화
    .regce_b     (1'b1),
    .rst_b       (reset),
    .we_b        (8'b0), //읽기 포트이므로 쓰기 사용하지 않음. 
    .addr_b      (cmd_bram_ad_b),
    .din_b       (64'b0), //사용하지 않음.
    .dout_b      (cmd_bram_dout_b)                         
);

//BRAM 인터페이스 ----------------------------------------------
reg obj_bram0_wen_a;
reg [8:0] obj_bram0_ad_a;
reg [71:0] obj_bram0_din_a;

reg obj_bram0_ren_b;
reg [8:0] obj_bram0_ad_b;
wire [71:0] obj_bram0_dout_b;


reg obj_bram1_wen_a;
reg [8:0] obj_bram1_ad_a;
reg [71:0] obj_bram1_din_a;

reg obj_bram1_ren_b;
reg [8:0] obj_bram1_ad_b;
wire [71:0] obj_bram1_dout_b;


reg cmd_bram_wen_a;
reg [8:0] cmd_bram_ad_a;
reg [63:0] cmd_bram_din_a;

reg cmd_bram_ren_b;
reg [8:0] cmd_bram_ad_b;
wire [63:0] cmd_bram_dout_b;
//--------------------------------------------------------------


reg [31:0] cmd_base_ff;

//cmd_start_pulse가 들어와서 command 패킷을 읽기 시작하면 처음에는 최대 256개의 오브젝트 행렬 패킷이 들어옴.
//이것들은 64비트 beat단위로 빠르게 읽고, 이후의 나오는 1word짜리 패킷들은 32비트 단위로 쪼개서 읽는 방식으로 구현할 예정임.
reg [15:0] obj_M_tem_array[8:0]; //M은 3개의 64비트 beat이 도착해야 완성됨. 최소 3클럭 소요
reg obj_M_tem_vld;
reg [31:0] obj_T_tem_array[2:0]; //T는 2개의 64비트 beat이 도착해야 완성됨. 최소 2클럭 소요
reg obj_T_tem_vld;




reg [3:0] state_ff, next_state_comb;
parameter IDLE = 0, START = 1;

always @(*) begin
    next_state_comb = state_ff;
    case(state_ff) 
        IDLE: begin
            if(cmd_start_pulse) begin //시작 펄스를 포착하면 START로 이동.
                next_state_comb = START;
            end
            else begin
                next_state_comb = IDLE;
            end
        end
        START: begin

        end
        default:  begin
        end
    endcase
end

always @(posedge clk) begin
    if(reset) begin
        cmd_base_ff <= 0;
    end
    else begin
        if(cmd_start_pulse) begin
            cmd_base_ff <= reg_cmd_base; //cmd_base_ff를 주어진 값으로 초기화 함.
        end
    end
end

always @(posedge clk) begin 
    if(reset) begin
        state_ff <= IDLE;
    end
    else begin
        state_ff <= next_state_comb;
    end
end


endmodule