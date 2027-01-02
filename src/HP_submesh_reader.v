module HP_submesh_reader (
    input wire clk,
    input wire reset,

    //GP_reg_file.v 모듈에게 제어레지스터 값 받음.
    input [31:0] reg_submesh_base, //서브메쉬 DDR3 베이스 주소
    input cmd_start_pulse, //프레임 시작할때 마다 펄스가 발생함.

    //HP_command_reader.v 모듈과 상호작용함 , CMD FIFO 인터페이스
    input cmd_FIFO_vld,
    input cmd_FIFO_FrameEnd,
    input [63:0] cmd_FIFO_data,
    output cmd_FIFO_r_ena, //cmd_FIFO_empty가 0일때 매 클럭 요청하면 bram지연 2클럭 후 전송됨. (cmd_FIFO_empty가 1일때 요청해도 어차피 데이터 안나옴).
    input cmd_FIFO_empty,
    input cmd_FIFO_full,

    // [AXI4 HP 포트 연결부] (Read Only, 나머지 쓰기 채널등은 사용하지 않음.)
    // AR (Address Read) 채널: DDR3에 주소를 던지는 채널
    output reg [31:0] axi_ar_addr,   // 읽기 시작 주소
    output wire [7:0] axi_ar_len,    // 버스트 길이: 127 (128번 연속으로 읽겠다는 뜻)
    output wire [2:0] axi_ar_size,   // 한 번에 읽는 크기: 3 (2^3 = 8바이트 = 64비트)
    output wire [1:0] axi_ar_burst,  // 버스트 타입: 1 (INCR, 주소가 자동으로 증가함)
    output reg        axi_ar_valid,  // 주소 유효함
    input  wire       axi_ar_ready,  // HP포트가 주소 받을 준비 됨

    // R (Read Data) 채널: DDR3에서 64비트씩 데이터가 들어오는 채널
    input  wire [63:0] axi_r_data,   // DDR3에서 오는 64비트 데이터
    input  wire        axi_r_last,   // 128번째 마지막 데이터일 때 1이 들어옴
    input  wire        axi_r_valid,  // 데이터 유효함
    output wire        axi_r_ready,  // 내가 데이터 받을 준비 됨 (Back-pressure 제어용)


    // [내부 FIFO 연결부] (vtx_stream_fifo에게 x,y,z값 16비트씩 총 48bit + 1bit(last_bit)을 전달함)
    output [15:0] p_vtx_x,
    output [15:0] p_vtx_y,
    output [15:0] p_vtx_z,
    output p_vtx_last,   // 서브메시 마지막 정점 플래그
    output p_vtx_valid,
    input p_vtx_ready, 
    input p_vtx_fifo_empty,
    input p_vix_fifo_almost_full,

    // 핑퐁 버퍼 연결, vtx_pingpong_buffer.v랑 연결함. 여기서는 U, V, 인덱스를 서브메쉬 데이터 읽어서 바로바로 쓰기요청함.
    output write_done_0, //채널 0의 마지막 데이터를 쓸때 같이 1로 주면 bank가 전환 됨(1클럭 펄스). 
    output write_done_1, //채널 1의 마지막 데이터를 쓸때 같이 1로 주면 bank가 전환 됨(1클럭 펄스).
    output write_done_2, //채널 2의 마지막 데이터를 쓸때 같이 1로 주면 bank가 전환 됨(1클럭 펄스).
    // Write 채널 -------------------------------------------------
    // Write Channel 0(BRAM) 
    output we_w0,
    output [7:0] addr_w0, //CHANNEL_0_1_DEPTH = 512이면 8비트가 할당되어서 0 ~ 255까지의 값을 가질 수 있고, 
    output [31:0] din_w0, //bank_sel에 따라 알아서 Ping이나 Pong으로 할당됨. 파이프라인 후 변환된 X, Y 저장용
    
    // Write Channel 1(BRAM)
    output we_w1,
    output [7:0] addr_w1, //CHANNEL_0_1_DEPTH = 512일때  0 ~ 255
    output [31:0] din_w1, //U, V 저장용

    // Write Channel 2(Distributed RAM)
    output we_w2, //쓰기포트 1개, 읽기포트 3개인 18 * 64 Distributed RAM 2개로 핑퐁버퍼가 구현됨.
    output [5:0] addr_w2,
    output [17:0] din_w2, //1/Z 저장용 
);

// 고정값 설정 (64비트 폭으로 128번 INCR 버스트)
assign axi_ar_len   = 8'd127; // 0부터 시작하므로 127이 128번을 의미
assign axi_ar_size  = 3'b011; // 8 Bytes (64 bits)
assign axi_ar_burst = 2'b01;  // INCR mode


endmodule