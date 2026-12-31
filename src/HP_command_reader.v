module HP_command_reader (
    input wire clk,
    input wire reset,

    input [31:0] reg_cmd_base, //GP_reg_file 모듈로부터 들어오는 DDR3 커멘드 버퍼 base
    input cmd_start_pulse, //GP_reg_file 모듈로 들어오는 start 펄스

    //오브젝트 패킷이 정해진 규격을 만족하지 않아서 256번째 OBJ 패킷의 마지막 beat에서 axi_r_last가 켜지지 않았을때 1로 설정됨.
    output reg obj_packet_size_error, 
    //256개의 각각 10개의 word로 이루어진 오브젝트 패킷의 첫번쨰 word에서 [31:30](opcode)이 2'b00이 아니면 1로 설정됨.
    output reg obj_packet_opcode_error, 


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

    //오브젝트 행렬, texture_id, 텍스쳐 해상도를 제공하는 인터페이스. 
    output obj_RAM_rdy, //이 값이 1인걸 확인하고 obj_RAM_ena로 요청을 해야 함!! 안그러면 그냥 요청이 씹힘.

    input [7:0] obj_RAM_id, //0 ~ 255사이의 값으로 BRAM의 주소로 변환되어서 사용됨.
    input obj_RAM_ena, //이 신호가 BRAM ena 신호라고 생각하면 됨. 두 클럭 연속으로 줘야 전체 오브젝트 패킷이 나옴. handshake가 아님!!!!!!!
    output reg [15:0] obj_RAM_M00,
    output reg [15:0] obj_RAM_M01,
    output reg [15:0] obj_RAM_M02,
    output reg [15:0] obj_RAM_M10,
    output reg [15:0] obj_RAM_M11,
    output reg [15:0] obj_RAM_M12,
    output reg [15:0] obj_RAM_M20,
    output reg [15:0] obj_RAM_M21,
    output reg [15:0] obj_RAM_M22,
    output reg obj_RAM_M_vld, //ena가 들어오고 세번째 클럭에 1로 설정됨.
    output reg [31:0] obj_RAM_T_x, 
    output reg [31:0] obj_RAM_T_y,
    output reg [31:0] obj_RAM_T_z,
    output reg obj_RAM_T_vld, //ena가 들어오고 두번째 클럭에 1로 설정됨.
    output reg [17:0] obj_RAM_texture_id,
    output reg obj_RAM_texture_id_vld,
    output reg [3:0] obj_RAM_T_log2,
    output reg obj_RAM_T_log2_vld,



    // Consumer FIFO Interface, HP_submesh_reader 모듈에서 command를 빼갈 수 있는 인터페이스
    output reg [63:0] cmd_FIFO_data, //64비트로 나오고 32비트짜리 명령어 2개가 한꺼번에 온다고 생각하면 됨.
    output reg cmd_FIFO_FrameEnd,
    output reg cmd_FIFO_vld,
    input cmd_FIFO_r_ena, //꼭 cmd_FIFO_empty를 확인하고 요청해야 함!, 요청 후 2클럭뒤에 c_cmd가 나옴.(BRAM 지연)
    //그리고 그냥 cmd_FIFO_r_ena <= !cmd_FIFO_empty;로 consumer가 작동해서 1클럭 동안 empty인데도 cmd_FIFO_r_ena를 줘도 알아서 BRAM읽기가 
    //막혀서 cmd_FIFO_vld는 1로 나오지 않아서 동작에는 전혀 지장없음. 

    // 상태 플래그
    output cmd_FIFO_empty,
    output cmd_FIFO_full

);
assign obj_RAM_rdy = obj_buffer_all_vld_ff;

assign cmd_FIFO_empty = cmd_buffer_empty;
assign cmd_FIFO_full = cmd_buffer_full;

parameter IDLE = 0;
parameter OBJ_AR_REQ = 1, CMD_AR_REQ = 2, AR_DRAIN = 3;
parameter OBJ_PACKET_PUSH = 1, CMD_PACKET_PUSH = 2, R_DRAIN = 3, OBJ_PACKET_ERROR = 4;

//OBJECT BRAM 정리. 
//BRAM0
//0번: [71:68]: reserved, [67:64]: T_log2(4비트), [63:32]: T_y, [31:0]: T_x
//1번: [71:64]: M22[7:0], [63:48]: M20, [47:32]: M02, [31:16]: M01, [15:0]: M00
//BRAM1
//0번: [71:50]: reserved, [49:32]: Texture_id(18비트), [31:0]: T_z
//1번: [71:64]: M22[15:8], [63:48]: M21, [47:32]: M12, [31:16]: M11, [15:0]: M10

reg [3:0] ar_state_ff, next_ar_state_comb;
reg [3:0] r_state_ff, next_r_state_comb;

reg [31:0] cmd_base_ff; //트리거가 와서 시작될때 주어진 값으로 초기화 됨.

//cmd_start_pulse가 들어와서 command 패킷을 읽기 시작하면 처음에는 반드시 256개의 오브젝트 행렬 패킷이 들어옴.
//이것들은 64비트 beat단위로 빠르게 읽고, 이후의 나오는 1word짜리 패킷들은 32비트 단위로 쪼개서 읽는 방식으로 구현할 예정임.
reg [15:0] obj_M_tem_array[8:0]; //M은 3개의 64비트 beat이 도착해야 완성됨. 최소 3클럭 소요, {M22, M21, M20, M12, M11, M10, M02, M01, M00}
reg obj_M_tem_vld_ff;
reg [31:0] obj_T_tem_array[2:0]; //T는 2개의 64비트 beat이 도착해야 완성됨. 최소 2클럭 소요, {T_z, T_y, T_x}
reg obj_T_tem_vld_ff;
reg [17:0] obj_texture_id_tem_ff;
reg obj_texture_id_tem_vld_ff;
reg [3:0] obj_T_log2_tem_ff;
reg obj_T_log2_tem_vld_ff;

reg [7:0] obj_wr_num_ff; //쓰기 직전에 고정해 두는 오브젝트 번호 (0 ~ 255), obj_packet_num_cnt_ff의 이전클럭 값을 가진다고 생각하면 됨.
//obj_packet_num_cnt_ff는 r_hs_comb가 발생하면 바로 증가하는데, 이러면 다음클럭에 bram 쓰기 제어신호에서 주소계산때 obj_wr_num_ff를 넣으면 됨.
reg [2:0] obj_packet_beat_cnt_ff; //0 ~ 4값을 가지고 R채널에 들어오는 데이터가 패킷의 몇번째 64비트 beat인가를 나타냄.
reg [7:0] obj_packet_num_cnt_ff; //0 ~ 255의 값을 가지고, 총 256개의 들어오는 오브젝트 패킷 개수를 카운팅 함.
reg obj_buffer_wr0_timing_ff; //OBJ BRAM에 쓰기신호를 줄 타이밍에 1클럭 펄스를 발생시킴. obj_bramx_sel_comb == 0에 해당되는 데이터를 쓰게됨.
reg obj_buffer_wr1_timing_ff; //OBJ BRAM에 쓰기신호를 줄 타이밍에 1클럭 펄스를 발생시킴. obj_bramx_sel_comb == 1에 해당되는 데이터를 쓰게됨.


reg obj_bram0_sel_comb; //0이면 obj_bram0_offset0_comb, 1이면 obj_bram0_offset1_comb
reg obj_bram1_sel_comb; //0이면 obj_bram1_offset0_comb, 1이면 obj_bram1_offset1_comb

wire [71:0] obj_bram0_offset1_comb = {obj_M_tem_array[8][7:0], obj_M_tem_array[6], obj_M_tem_array[2], obj_M_tem_array[1], obj_M_tem_array[0]};
wire [71:0] obj_bram0_offset0_comb = {4'b0, obj_T_log2_tem_ff[3:0], obj_T_tem_array[1], obj_T_tem_array[0]};
wire [71:0] obj_bram1_offset1_comb = {obj_M_tem_array[8][15:8], obj_M_tem_array[7], obj_M_tem_array[5], obj_M_tem_array[4], obj_M_tem_array[3]};
wire [71:0] obj_bram1_offset0_comb = {22'b0, obj_texture_id_tem_ff[17:0], obj_T_tem_array[2]};

reg [63:0] cmd_tem64_ff; //R채널에서 들어오는 64비트 Command 데이터를 일시적으로 저장함. 파이프라인 레지스터 느낌? cmd_bram_din_a에 바로 연결됨.
reg cmd_tem64_vld_ff;

//일단 command를 1KiB씩 burst로 읽어올 예정(64비트씩 128번), 그리고 cmd버퍼는 BRAM 1개고 4KiB이므로 4번의 버스트를 담아올 수 있음.
//obj버퍼는 BRAM 2개고 최대 256개의 오브젝트 패킷을 저장함. 오브젝트 등록 패킷 하나당 5beat이기 떄문에 총 256 * 5 beat이고, 128beat씩 버스트로 읽어오기 떄문에
//처음의 10번의 burst는 obj버퍼에 저장하고 이후의 데이터들은 cmd버퍼에 저장하는식으로 단순화하면 됨.
reg [3:0] ar_counter_ff; //처음 10번의 AR채널 요청 카운팅.
reg ar_obj_flag_ff; //오브젝트 테이블 전부 등록 완료시 1로 설정됨. 

reg [31:0] ar_next_addr_ff;   // 다음 AR 요청 주소 (1KiB씩 증가)
reg [2:0]  cmd_space_cnt_ff;  // 남은 예약 가능 1KiB 블럭 수 (0 ~ 4). 처음에 4로 초기화하고
//AR채널 handshake완료시 -1 감소, cmd_buffer_rd_ptr_ff가 증가하면 +1 증가임. 그리고 cmd_space_cnt_ff != 0 일떄 AR채널 요청이 일어남.

reg find_frame_end_packet_ff; //R채널에서 FrameEnd 패킷을 opcode 통해서 검출하면 즉시 ar_state FSM으로 전달함. 펄스면 안되고 계속 1을 유지해야 함.
//진행중인 AR 채널 헨드쉐이크가 끝난 후에 AR_DRAIN로 가야하기 떄문. 
//FrameEnd 패킷이 나오면 find_frame_end_packet_comb만 1로 ar_state에게 보내고, R 쪽은 현재 받고 있던 그 1KiB(128 beat) 버스트를 axi_r_last까지 마저 채워 wr_ptr을 +1 한 뒤 R_DRAIN으로 넘어가야 함!!!
reg find_cmd_buffer_rd_ptr_plus_comb; //커멘드 버퍼의 읽기 포인터가 1 증가하는 순간을 포착해 1이 되는 신호. 한클럭 늦어도 상관없음. 

//cmd 버퍼는 4KiB의 BRAM을 1KiB씩 4등분하고, 각각의 1KiB블록이 모두 소진되면 AR채널로 요청을 하는 방식으로 단순화 할 생각임.
reg [2:0] cmd_buffer_wr_ptr_ff; //[1:0] 부분이 1KiB 크기의 4개의 블럭중 하나를 가르킴.
reg [2:0] cmd_buffer_rd_ptr_ff;
reg [6:0] cmd_buffer_wr_counter128_ff; //128개의 beat가 오면 하나씩 증가시키면서 cmd buffer에 저장함.
reg [6:0] cmd_buffer_rd_counter128_ff; //128개의 beat를 외부에서 읽을때마다 하나씩 증가시킴.
wire cmd_buffer_empty = (cmd_buffer_rd_ptr_ff == cmd_buffer_wr_ptr_ff); //1: 버퍼가 비어있음, 0: 버퍼가 비어있지 않음
wire cmd_buffer_full  = (cmd_buffer_rd_ptr_ff[2] != cmd_buffer_wr_ptr_ff[2]) && (cmd_buffer_rd_ptr_ff[1:0] == cmd_buffer_wr_ptr_ff[1:0]); //1: 버퍼가 가득 참, 0: 버퍼가 가득 차있지 않음.
wire [2:0] cmd_buffer_used_cnt = cmd_buffer_wr_ptr_ff - cmd_buffer_rd_ptr_ff; //사용된 블럭 개수 0 ~ 4, 4이면 cmd_buffer_full이 1임.


wire ar_hs_comb = axi_ar_valid && axi_ar_ready;
wire r_hs_comb = axi_r_valid && axi_r_ready;

reg [4:0] inflight_burst_cnt_ff; // 0 ~ 14(OBJ 10개, CMD 4개) 현재 AR채널이 요청했고 아직 도착하지 않은 burst 개수를 나타냄.
//AR채널 handshake완료시 +1 증가, R채널에서 axi_r_last && axi_r_valid && axi_r_ready로 버스트 수신 완료시 -1 감소함. 이 값이 0이 될때까지 R_DRAIN에서 axi_r_ready를 올리고 대기함.
wire drain_done_comb = !axi_ar_valid && (inflight_burst_cnt_ff == 5'd0) && (ar_state_ff == AR_DRAIN) && (r_state_ff  == R_DRAIN);


//BRAM 모듈 인터페이스, 2클럭 고정지연 ----------------------------------------------
reg obj_bram0_wen_a; 
reg [8:0] obj_bram0_ad_a;
wire [71:0] obj_bram0_din_a = (obj_bram0_sel_comb == 0) ? obj_bram0_offset0_comb : obj_bram0_offset1_comb;

reg obj_bram0_ren_b;
reg [8:0] obj_bram0_ad_b;
wire [71:0] obj_bram0_dout_b;


reg obj_bram1_wen_a;
reg [8:0] obj_bram1_ad_a;
wire [71:0] obj_bram1_din_a = (obj_bram1_sel_comb == 0) ? obj_bram1_offset0_comb : obj_bram1_offset1_comb;

reg obj_bram1_ren_b;
reg [8:0] obj_bram1_ad_b;
wire [71:0] obj_bram1_dout_b;


reg cmd_bram_wen_a;
wire [8:0] cmd_bram_ad_a = {cmd_buffer_wr_ptr_ff[1:0], cmd_buffer_wr_counter128_ff[6:0]};
wire [63:0] cmd_bram_din_a = cmd_tem64_ff;

reg cmd_bram_ren_b;
wire [8:0] cmd_bram_ad_b = {cmd_buffer_rd_ptr_ff[1:0], cmd_buffer_rd_counter128_ff[6:0]};
wire [63:0] cmd_bram_dout_b;
//---------------------------------------------------------------------------------
//OBJECT BRAM 정리. 
//BRAM0
//0번: [71:68]: reserved, [67:64]: T_log2(4비트), [63:32]: T_y, [31:0]: T_x
//1번: [71:64]: M22[7:0], [63:48]: M20, [47:32]: M02, [31:16]: M01, [15:0]: M00
//BRAM1
//0번: [71:50]: reserved, [49:32]: Texture_id(18비트), [31:0]: T_z
//1번: [71:64]: M22[15:8], [63:48]: M21, [47:32]: M12, [31:16]: M11, [15:0]: M10


//오브젝트 버퍼에 유효한 값이 전부 차면 1로 설정됨. 처음에 cmd_start_pulse가 오면 0으로 초기화 됨. 
//프레임 완성 후에도 1을 유지하다가 다음 cmd_start_pulse때 초기화되는 느낌으로
reg obj_buffer_all_vld_ff;
reg obj_buffer_offset_bit_ff;
reg [1:0] obj_rd_vld_sr_ff; // 2비트 left 쉬프트 레지스터, BRAM 지연만큼 obj_bramx_ren_b를 지연시킴, [1] == 1이면 현재 dout_b가 유효
reg [1:0] obj_rd_off_sr_ff; // 2비트 쉬프트 레지스터, [1]: 해당 읽기의 offset (0: T/tex/log2, 1: M)


reg [1:0] cmd_buffer_rd_vld_sr_ff; //2비트 쉬프트 레지스터, BRAM 지연만큼 cmd_bram_ren_b를 지연시킴, [1] == 1이면 현재 dout_b가 유효 
reg [6:0] cmd_buffer_rd_counter128_delay_ff; //cmd_buffer_rd_counter128_ff를 1클럭전값을 저장하는 플립플롭

always @(posedge clk) begin 
    if (reset) begin
        obj_buffer_all_vld_ff    <= 1'b0;
        obj_buffer_offset_bit_ff <= 1'b0;
        obj_rd_vld_sr_ff         <= 2'b00;
        obj_rd_off_sr_ff         <= 2'b00;
    end
    else if ((r_state_ff == IDLE) && cmd_start_pulse) begin
        // 새 프레임 시작 시 초기화
        obj_buffer_all_vld_ff    <= 1'b0;
        obj_buffer_offset_bit_ff <= 1'b0;
        obj_rd_vld_sr_ff         <= 2'b00;
        obj_rd_off_sr_ff         <= 2'b00;
    end
    else if (obj_buffer_wr1_timing_ff && (obj_wr_num_ff == 8'd255) && (r_state_ff == CMD_PACKET_PUSH)) begin
        // 255번 offset 1 쓰기 완료(all_vld 상승) 시 읽기 상태까지 함께 초기화
        obj_buffer_all_vld_ff    <= 1'b1;
        obj_buffer_offset_bit_ff <= 1'b0;
        obj_rd_vld_sr_ff         <= 2'b00;
        obj_rd_off_sr_ff         <= 2'b00;
    end
    else begin
        // 두 BRAM 모두 읽기 활성화일 때만 토글 (그 외에는 0 복귀)
        if (obj_bram0_ren_b && obj_bram1_ren_b) begin
            obj_buffer_offset_bit_ff <= ~obj_buffer_offset_bit_ff;
        end
        else begin
            obj_buffer_offset_bit_ff <= 1'b0;
        end

        // BRAM 2클럭 지연 추적 (regce_b = 1'b1이라 en_b와 무관하게 계속 시프트)
        obj_rd_vld_sr_ff <= {obj_rd_vld_sr_ff[0], (obj_bram0_ren_b && obj_bram1_ren_b)};
        obj_rd_off_sr_ff <= {obj_rd_off_sr_ff[0], obj_buffer_offset_bit_ff};
    end
end

always @(*) begin // Object 버퍼 읽기
    obj_bram0_ren_b     = (obj_buffer_all_vld_ff && obj_RAM_ena);
    obj_bram0_ad_b[8:0] = {obj_RAM_id[7:0], obj_buffer_offset_bit_ff};
    obj_bram1_ren_b     = (obj_buffer_all_vld_ff && obj_RAM_ena);
    obj_bram1_ad_b[8:0] = {obj_RAM_id[7:0], obj_buffer_offset_bit_ff};

    // 1번 주소 (M 행렬)
    obj_RAM_M00   = obj_bram0_dout_b[15:0];
    obj_RAM_M01   = obj_bram0_dout_b[31:16];
    obj_RAM_M02   = obj_bram0_dout_b[47:32];
    obj_RAM_M10   = obj_bram1_dout_b[15:0];
    obj_RAM_M11   = obj_bram1_dout_b[31:16];
    obj_RAM_M12   = obj_bram1_dout_b[47:32];
    obj_RAM_M20   = obj_bram0_dout_b[63:48];
    obj_RAM_M21   = obj_bram1_dout_b[63:48];
    obj_RAM_M22   = {obj_bram1_dout_b[71:64], obj_bram0_dout_b[71:64]};
    obj_RAM_M_vld = obj_rd_vld_sr_ff[1] && (obj_rd_off_sr_ff[1] == 1'b1);

    // 0번 주소 (T, texture_id, T_log2)
    obj_RAM_T_x            = obj_bram0_dout_b[31:0];
    obj_RAM_T_y            = obj_bram0_dout_b[63:32];
    obj_RAM_T_z            = obj_bram1_dout_b[31:0];
    obj_RAM_T_vld          = obj_rd_vld_sr_ff[1] && (obj_rd_off_sr_ff[1] == 1'b0);

    obj_RAM_texture_id     = obj_bram1_dout_b[49:32];
    obj_RAM_texture_id_vld = obj_rd_vld_sr_ff[1] && (obj_rd_off_sr_ff[1] == 1'b0);

    obj_RAM_T_log2         = obj_bram0_dout_b[67:64];
    obj_RAM_T_log2_vld     = obj_rd_vld_sr_ff[1] && (obj_rd_off_sr_ff[1] == 1'b0);
end

always @(posedge clk) begin //Consumer 인터페이스
    if(reset) begin
        cmd_buffer_rd_counter128_ff <= 0;
        cmd_buffer_rd_ptr_ff <= 0;

        cmd_buffer_rd_vld_sr_ff[1:0] <= 0;

        cmd_buffer_rd_counter128_delay_ff <= 0;
    end
    else if ((r_state_ff == IDLE) && cmd_start_pulse) begin
        // 새 프레임 시작 시 초기화
        cmd_buffer_rd_counter128_ff <= 0;
        cmd_buffer_rd_ptr_ff <= 0;

        cmd_buffer_rd_vld_sr_ff[1:0] <= 0;

        cmd_buffer_rd_counter128_delay_ff <= 0;
    end
    else begin
        cmd_buffer_rd_vld_sr_ff[1:0] <= {cmd_buffer_rd_vld_sr_ff[0], cmd_bram_ren_b};
        if(cmd_bram_ren_b && !cmd_FIFO_empty) cmd_buffer_rd_counter128_ff <= cmd_buffer_rd_counter128_ff + 1;
        if(cmd_buffer_rd_counter128_ff == 127 && cmd_bram_ren_b && !cmd_FIFO_empty) cmd_buffer_rd_ptr_ff <= cmd_buffer_rd_ptr_ff + 1; 

        cmd_buffer_rd_counter128_delay_ff <= cmd_buffer_rd_counter128_ff;

    end
end

always @(*) begin
    cmd_bram_ren_b = cmd_FIFO_r_ena && !cmd_buffer_empty;
    find_cmd_buffer_rd_ptr_plus_comb = ((cmd_buffer_rd_counter128_delay_ff == 127) && (cmd_buffer_rd_counter128_ff == 0)); 

    cmd_FIFO_data[63:0] = cmd_bram_dout_b;
    cmd_FIFO_FrameEnd = cmd_buffer_rd_vld_sr_ff[1] && ((cmd_bram_dout_b[63:62] == 2'b11) || (cmd_bram_dout_b[31:30] == 2'b11));
    cmd_FIFO_vld = (cmd_buffer_rd_vld_sr_ff[1]);
end

always @(posedge clk) begin //inflight_burst_cnt_ff
    if (reset) begin
        inflight_burst_cnt_ff <= 5'd0;
    end else begin
        case ({ar_hs_comb, (r_hs_comb && axi_r_last)})
            2'b10:   inflight_burst_cnt_ff <= inflight_burst_cnt_ff + 5'd1;
            2'b01:   inflight_burst_cnt_ff <= inflight_burst_cnt_ff - 5'd1;
            default: inflight_burst_cnt_ff <= inflight_burst_cnt_ff; // 00, 11은 유지
        endcase
    end
end

always @(*) begin //r_state, ar_state next update, BRAM 쓰기신호 제어
    next_ar_state_comb = ar_state_ff;
    next_r_state_comb = r_state_ff;

    //BRAM 쓰기 관련 제어신호들 -----------
    obj_bram0_wen_a = 0; //읽기포트 들은 Consumer 인터페이스 로직에서 할당함.
    obj_bram0_ad_a[8:0] = 0;
    obj_bram0_sel_comb = 0;

    obj_bram1_wen_a = 0;
    obj_bram1_ad_a[8:0] = 0;
    obj_bram1_sel_comb = 0;

    cmd_bram_wen_a = 0;
    //------------------------------------

    if(obj_buffer_wr0_timing_ff && obj_T_log2_tem_vld_ff && obj_texture_id_tem_vld_ff && obj_T_tem_vld_ff) begin //필요한 데이터들이 다 vld가 1로 유효해진 첫 클럭에 BRAM쓰기 신호 출력
        obj_bram0_wen_a = 1;
        obj_bram0_ad_a[8:0] = {obj_wr_num_ff, 1'b0};
        obj_bram0_sel_comb = 0;

        obj_bram1_wen_a = 1;
        obj_bram1_ad_a[8:0] = {obj_wr_num_ff, 1'b0};
        obj_bram1_sel_comb = 0;
    end

    if(obj_buffer_wr1_timing_ff && obj_M_tem_vld_ff) begin ////필요한 데이터의 vld가 1로 유효해진 첫 클럭(obj_buffer_wr1_timing_ff)에 BRAM쓰기 신호 출력
        obj_bram0_wen_a = 1;
        obj_bram0_ad_a[8:0] = {obj_wr_num_ff, 1'b1};
        obj_bram0_sel_comb = 1;

        obj_bram1_wen_a = 1;
        obj_bram1_ad_a[8:0] = {obj_wr_num_ff, 1'b1};
        obj_bram1_sel_comb = 1;
    end

    case(ar_state_ff) 
        IDLE: begin
            if(cmd_start_pulse) begin //시작 펄스를 포착하면 OJB_AR_REQ로 이동
                next_ar_state_comb = OBJ_AR_REQ;
            end
            else begin
                next_ar_state_comb = IDLE;
            end
        end
        OBJ_AR_REQ: begin //총 10번의 128 beat burst를 요청함. (256개의 오브젝트 패킷)
            if((ar_counter_ff == 10) && ar_obj_flag_ff) begin
                next_ar_state_comb = CMD_AR_REQ;
            end
            else begin
                next_ar_state_comb = OBJ_AR_REQ;
            end
        end
        CMD_AR_REQ: begin //이후 CMD FIFO 상황을 보고 AR채널로 command 데이터 패킷을 요청함.
            if(find_frame_end_packet_ff && (axi_ar_valid == 0)) begin
                next_ar_state_comb = AR_DRAIN;
            end
            else begin
                next_ar_state_comb = CMD_AR_REQ;
            end
        end
        AR_DRAIN: begin //R채널이 FrameEnd packet 이후의 burst데이터들을 모두 받아내서 더이상 데이터가 오지 않을때까지 대기후 IDLE로 이동함.
            if(drain_done_comb) begin
                next_ar_state_comb = IDLE;
            end
            else begin
                next_ar_state_comb = AR_DRAIN;
            end
        end
        default:  begin
            next_ar_state_comb = ar_state_ff;
        end
    endcase


    case(r_state_ff) 
        IDLE: begin
            if(cmd_start_pulse) begin //시작 펄스를 포착하면 OBJ_PACKET_PUSH로 이동.
                next_r_state_comb = OBJ_PACKET_PUSH;
            end
            else begin
                next_r_state_comb = IDLE;
            end
        end
        OBJ_PACKET_PUSH: begin
            if(r_hs_comb && (obj_packet_beat_cnt_ff == 0) && (axi_r_data[31:30] != 2'b00)) begin
                next_r_state_comb = OBJ_PACKET_ERROR; //이러면 obj_packet_opcode_error 이므로 OBJ_PACKET_ERROR로 이동
            end
            else if(obj_packet_num_cnt_ff == 255 && (obj_packet_beat_cnt_ff == 4) && r_hs_comb) begin
                if(axi_r_last) begin
                    next_r_state_comb = CMD_PACKET_PUSH; //여기서 axi_r_last가 와야 함
                end
                else begin
                    next_r_state_comb = OBJ_PACKET_ERROR; //이러면 obj_packet_size_error 이므로 OBJ_PACKET_ERROR로 이동
                end
            end
            else begin
                next_r_state_comb = OBJ_PACKET_PUSH;
            end
        end
        CMD_PACKET_PUSH: begin
            if(cmd_tem64_vld_ff) begin
                cmd_bram_wen_a = 1;
            end
            else begin
                cmd_bram_wen_a = 0;
            end

            if(find_frame_end_packet_ff && (cmd_buffer_wr_counter128_ff == 127) && cmd_tem64_vld_ff) begin
                //FrameEnd 패킷이 검출된 burst 블록에서 cmd_buffer_wr_ptr이 업데이트 되는 클럭에지떄 R_DRAIN으로 state를 바꿈.
                next_r_state_comb = R_DRAIN;
            end
            else begin
                next_r_state_comb = CMD_PACKET_PUSH;
            end
        end
        R_DRAIN: begin
            if(drain_done_comb) begin
                next_r_state_comb = IDLE;
            end
            else begin
                next_r_state_comb = R_DRAIN;
            end
        end
        OBJ_PACKET_ERROR: begin
            next_r_state_comb = OBJ_PACKET_ERROR; 
        end
        default:  begin
        end
    endcase
end

always @(posedge clk) begin //ar_state FSM
    if(reset) begin
        cmd_base_ff      <= 32'd0;
        ar_next_addr_ff  <= 32'd0;
        ar_counter_ff    <= 4'd0;
        ar_obj_flag_ff   <= 1'b0;
        cmd_space_cnt_ff <= 3'd4; //4로 초기화임.

        axi_ar_burst     <= 2'd1;   // INCR
        axi_ar_len       <= 8'd127; // 128 beats
        axi_ar_size      <= 3'd3;   // 8 bytes/beat
        axi_ar_valid     <= 1'b0;
        axi_ar_addr      <= 32'd0;
    end
    else begin
        axi_ar_burst <= 1; //여기 값들은 그냥 고정할 예정. axi_ar_valid와 axi_ar_addr만 제어할거임.
        axi_ar_len <= 127;
        axi_ar_size <= 3;

        if(cmd_start_pulse && (ar_state_ff == IDLE)) begin //ar_state_ff가 OBJ_AR_REQ로 넘어가는 순간.
            cmd_space_cnt_ff <= 3'd4; //4로 초기화
        end
        else begin
            case ({((ar_state_ff == CMD_AR_REQ) && ar_hs_comb), find_cmd_buffer_rd_ptr_plus_comb})
                2'b10:   cmd_space_cnt_ff <= cmd_space_cnt_ff - 3'd1;
                2'b01:   cmd_space_cnt_ff <= cmd_space_cnt_ff + 3'd1;
                default: cmd_space_cnt_ff <= cmd_space_cnt_ff;
            endcase
        end

        case(ar_state_ff)
            IDLE: begin
                axi_ar_valid <= 1'b0;
                if (cmd_start_pulse) begin
                    cmd_base_ff     <= reg_cmd_base;
                    ar_next_addr_ff <= reg_cmd_base + 10240;
                    ar_counter_ff   <= 4'd0;
                    ar_obj_flag_ff  <= 1'b0;
                end
            end
            OBJ_AR_REQ: begin
                axi_ar_addr[31:0] <= cmd_base_ff + {18'b0, ar_counter_ff[3:0], 10'b0}; //axi_ar_len가 127이기 때문에 한번에 1KiB씩 요청함.
                if ((axi_ar_valid == 1) && (axi_ar_ready == 1)) begin
                    // 핸드셰이크 완료 -> 다음 클록에 valid를 내리고 카운터 증가
                    axi_ar_valid  <= 1'b0;
                    ar_counter_ff <= ar_counter_ff + 1'b1;
                    ar_obj_flag_ff <= (ar_counter_ff == 9) ? 1 : 0; //10번째 주소까지 전달 완료되면 1로 설정함.
                end
                if ((axi_ar_valid == 1) && (axi_ar_ready == 0)) begin
                    //axi_ar_ready가 올때까지 현재 값을 유지함.
                    axi_ar_valid  <= axi_ar_valid;
                end
                if ((axi_ar_valid == 0)) begin
                    // valid가 0인 1클록 뒤에, 이미 갱신된 ar_counter_ff로 새 주소 + valid 올림
                    axi_ar_valid  <= (ar_counter_ff == 10) ? 1'b0 : 1'b1; //ar_counter_ff == 10 이면 ar_state는 CMD_AR_REQ로 이동함.
                    ar_counter_ff <= (ar_counter_ff == 10) ? 0 : ar_counter_ff;
                end
            end
            CMD_AR_REQ: begin
                axi_ar_addr  <= ar_next_addr_ff;
                if((axi_ar_valid == 1) && (axi_ar_ready == 1)) begin
                    //handshake 완료 시 axi_ar_valid를 일단 내리고 ar_next_addr_ff를 업데이트 함.
                    axi_ar_valid    <= 1'b0;
                    ar_next_addr_ff <= ar_next_addr_ff + 32'd1024;
                end
                if((axi_ar_valid == 1) && (axi_ar_ready == 0)) begin
                    //axi_ar_ready가 올때까지 현재 값을 유지함.
                    axi_ar_valid  <= axi_ar_valid;
                end
                if((axi_ar_valid == 0)) begin
                    if ((cmd_space_cnt_ff != 3'd0) && !find_frame_end_packet_ff) begin 
                        axi_ar_valid <= 1'b1;
                    end
                    else begin
                        axi_ar_valid <= 1'b0;
                    end
                end
            end
            AR_DRAIN: begin
            end
            default: begin
            end
        endcase
    end
end

always @(posedge clk) begin //r_state FSM
    if(reset) begin
        axi_r_ready <= 0; 

        obj_packet_size_error <= 0;
        obj_packet_opcode_error <= 0;

        find_frame_end_packet_ff <= 0;

        obj_packet_beat_cnt_ff <= 0;
        obj_packet_num_cnt_ff <= 0;
        obj_buffer_wr0_timing_ff <= 0;
        obj_buffer_wr1_timing_ff <= 0;

        cmd_tem64_ff <= 0;
        cmd_tem64_vld_ff <= 0;
        obj_M_tem_array[0] <= 0;
        obj_M_tem_array[1] <= 0;
        obj_M_tem_array[2] <= 0;
        obj_M_tem_array[3] <= 0;
        obj_M_tem_array[4] <= 0;
        obj_M_tem_array[5] <= 0;
        obj_M_tem_array[6] <= 0;
        obj_M_tem_array[7] <= 0;
        obj_M_tem_array[8] <= 0;
        obj_M_tem_vld_ff <= 0;
        obj_T_tem_array[0] <= 0;
        obj_T_tem_array[1] <= 0;
        obj_T_tem_array[2] <= 0;
        obj_T_tem_vld_ff <= 0;
        obj_texture_id_tem_ff <= 0;
        obj_texture_id_tem_vld_ff <= 0;
        obj_T_log2_tem_ff <= 0;
        obj_T_log2_tem_vld_ff <= 0;

        //cmd_buffer_rd_ptr_ff <= 0;
        cmd_buffer_wr_ptr_ff <= 0;
        //cmd_buffer_rd_counter128_ff <= 0;
        cmd_buffer_wr_counter128_ff <= 0;
        
        obj_wr_num_ff <= 0; //쓰기 직전에 고정해 두는 오브젝트 번호 (0 ~ 255)
    end
    else begin
        obj_buffer_wr0_timing_ff <= 1'b0; //기본 0으로 설정해 1클럭 펄스 보장.
        obj_buffer_wr1_timing_ff <= 1'b0;

        case(r_state_ff)
            IDLE: begin
                if(cmd_start_pulse) begin
                    axi_r_ready <= 1; 

                    obj_packet_size_error <= 0;
                    obj_packet_opcode_error <= 0;

                    find_frame_end_packet_ff <= 0;

                    obj_packet_beat_cnt_ff <= 0;
                    obj_packet_num_cnt_ff <= 0;
                    obj_buffer_wr0_timing_ff <= 0;
                    obj_buffer_wr1_timing_ff <= 0;

                    cmd_tem64_vld_ff <= 0; //데이터 레지스터는 초기화하지 않고 vld만 초기화 해줌.
                    obj_M_tem_vld_ff <= 0;
                    obj_T_tem_vld_ff <= 0;
                    obj_texture_id_tem_vld_ff <= 0;
                    obj_T_log2_tem_vld_ff <= 0;

                    //cmd_buffer_rd_ptr_ff <= 0; //FIFO 읽기 포인터는 여기서 초기화하지 않고, Consumer 인터페이스 쪽에서 사용할 예정.
                    cmd_buffer_wr_ptr_ff <= 0;
                    //cmd_buffer_rd_counter128_ff <= 0;
                    cmd_buffer_wr_counter128_ff <= 0;

                    obj_wr_num_ff <= 0; //쓰기 직전에 고정해 두는 오브젝트 번호 (0 ~ 255)
                end
            end
            OBJ_PACKET_PUSH: begin
                axi_r_ready <= 1'b1;

                if (r_hs_comb) begin
                    if((obj_packet_beat_cnt_ff == 0) && axi_r_data[31:30] != 2'b00) begin
                        obj_packet_opcode_error <= 1; //동시에 r_state는 OBJ_PACKET_ERROR로 이동
                    end
                    if((obj_packet_num_cnt_ff == 255) && (obj_packet_beat_cnt_ff == 4) && r_hs_comb && !axi_r_last) begin
                        obj_packet_size_error <= 1; //동시에 r_state는 OBJ_PACKET_ERROR로 이동
                    end

                    obj_M_tem_array[0] <= (obj_packet_beat_cnt_ff == 2) ? axi_r_data[15:0]  : obj_M_tem_array[0];        // M00 (W4)
                    obj_M_tem_array[1] <= (obj_packet_beat_cnt_ff == 2) ? axi_r_data[47:32] : obj_M_tem_array[1];        // M01 (W5)
                    obj_M_tem_array[2] <= (obj_packet_beat_cnt_ff == 2) ? axi_r_data[63:48] : obj_M_tem_array[2];        // M02 (W5)
                    obj_M_tem_array[3] <= (obj_packet_beat_cnt_ff == 3) ? axi_r_data[15:0]  : obj_M_tem_array[3];        // M10 (W6)
                    obj_M_tem_array[4] <= (obj_packet_beat_cnt_ff == 3) ? axi_r_data[31:16] : obj_M_tem_array[4];        // M11 (W6)
                    obj_M_tem_array[5] <= (obj_packet_beat_cnt_ff == 3) ? axi_r_data[47:32] : obj_M_tem_array[5];        // M12 (W7)
                    obj_M_tem_array[6] <= (obj_packet_beat_cnt_ff == 3) ? axi_r_data[63:48] : obj_M_tem_array[6];        // M20 (W7)
                    obj_M_tem_array[7] <= (obj_packet_beat_cnt_ff == 4) ? axi_r_data[15:0]  : obj_M_tem_array[7];        // M21 (W8)
                    obj_M_tem_array[8] <= (obj_packet_beat_cnt_ff == 4) ? axi_r_data[31:16] : obj_M_tem_array[8];        // M22 (W8)
                    obj_M_tem_vld_ff <= (obj_packet_beat_cnt_ff == 4) ? 1'b1 : obj_M_tem_vld_ff;

                    obj_T_tem_array[0] <= (obj_packet_beat_cnt_ff == 0) ? axi_r_data[63:32] : obj_T_tem_array[0];        // T_x (W1)
                    obj_T_tem_array[1] <= (obj_packet_beat_cnt_ff == 1) ? axi_r_data[31:0]  : obj_T_tem_array[1];        // T_y (W2)
                    obj_T_tem_array[2] <= (obj_packet_beat_cnt_ff == 1) ? axi_r_data[63:32] : obj_T_tem_array[2];        // T_z (W3)
                    obj_T_tem_vld_ff <= (obj_packet_beat_cnt_ff == 1) ? 1'b1 : obj_T_tem_vld_ff;

                    obj_texture_id_tem_ff     <= (obj_packet_beat_cnt_ff == 0) ? axi_r_data[25:8] : obj_texture_id_tem_ff;     
                    obj_texture_id_tem_vld_ff <= (obj_packet_beat_cnt_ff == 0) ? 1'b1 : obj_texture_id_tem_vld_ff;

                    obj_T_log2_tem_ff <= (obj_packet_beat_cnt_ff == 0) ? axi_r_data[29:26] : obj_T_log2_tem_ff;        
                    obj_T_log2_tem_vld_ff <= (obj_packet_beat_cnt_ff == 0) ? 1'b1 : obj_T_log2_tem_vld_ff;

                    obj_packet_beat_cnt_ff <= (obj_packet_beat_cnt_ff == 4) ? 3'd0 : obj_packet_beat_cnt_ff + 3'd1; //0 ~ 4까지 증가후 0으로 초기화.
                    //오브젝트 패킷 하나당 5beat이므로 5번째 데이터가 도착할 때마다 obj_packet_num_cnt_ff를 1씩 증가시킴.
                    obj_packet_num_cnt_ff <= (obj_packet_beat_cnt_ff == 4) ? obj_packet_num_cnt_ff + 8'd1 : obj_packet_num_cnt_ff; 

                    if (obj_packet_beat_cnt_ff == 3'd1) begin
                        obj_buffer_wr0_timing_ff <= 1'b1; //1클럭 펄스
                        obj_wr_num_ff            <= obj_packet_num_cnt_ff;
                    end
                    if (obj_packet_beat_cnt_ff == 3'd4) begin
                        obj_buffer_wr1_timing_ff <= 1'b1; //1클럭 펄스
                        obj_wr_num_ff            <= obj_packet_num_cnt_ff; // +1 전의 현재 번호 저장
                    end
                end
            end
            CMD_PACKET_PUSH: begin 
                //OBJ_PACKET_PUSH -> CMD_PACKET 으로 가는 클럭에지때 obj_packet_num_cnt_ff는 255->0(오버플로우),
                //obj_packet_beat_cnt_ff도 4->0으로 설정됨. 그리고 axi_r_ready도 1로 유지되는 상황임.
                //그리고 지금까지 128 beat burst 10번(10KiB)를 수신한 상황이고, 이제부터 새로운 128 beat burst의 첫 beat를 받아야 하는 시점임.

                //r_state FSM에서는 fifo_full이나 이런걸 고려하지 않음. ar_state에서 알아서 fifo가 넘치지 않게 조절해줬어야 함.
                axi_r_ready <= 1'b1;
                
                if(r_hs_comb) begin
                    cmd_tem64_ff <= axi_r_data;
                    cmd_tem64_vld_ff <= 1; //즉 cmd_tem64_vld_ff는 1클럭 펄스임. 그래서 연속으로 vld가 1이라면 다 다른 데이터라는 의미임.
                    //한번 FrameEnd 패킷이 검출되면 즉시 find_frame_end_packet_ff을 1로 설정하고 이후의 데이터에 관계없이 1로 유지됨.
                    find_frame_end_packet_ff <= ((axi_r_data[31:30] == 2'b11) || (axi_r_data[63:62] == 2'b11)) ? 1 : find_frame_end_packet_ff;
                end
                else begin
                    cmd_tem64_vld_ff <= 0;
                end

                if(cmd_tem64_vld_ff) begin
                    cmd_buffer_wr_counter128_ff[6:0] <= cmd_buffer_wr_counter128_ff[6:0] + 1; //자연스럽게 127 -> 0으로 오버플로우 됨.
                    cmd_buffer_wr_ptr_ff <= (cmd_buffer_wr_counter128_ff == 127) ? cmd_buffer_wr_ptr_ff + 1 : cmd_buffer_wr_ptr_ff;
                end
            end
            R_DRAIN: begin
                if(drain_done_comb) begin
                    axi_r_ready <= 0;
                end
                else begin
                    axi_r_ready <= 1; //계속 axi_r_ready를 1로 유지해서 AR채널에서 사전에 요청했던 모든 데이터를 다 받아줌.
                end
            end
            OBJ_PACKET_ERROR: begin
            end
            default: begin
                axi_r_ready <= 1'b0;
            end
        endcase
    end
end

always @(posedge clk) begin 
    if(reset) begin
        ar_state_ff <= IDLE;
        r_state_ff <= IDLE;
    end
    else begin
        ar_state_ff <= next_ar_state_comb;
        r_state_ff <= next_r_state_comb;
    end
end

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
    .DATA_WIDTH(72),                      // 72비트 데이터 폭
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
    .DATA_WIDTH(64),                      // 64비트 데이터 폭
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


endmodule