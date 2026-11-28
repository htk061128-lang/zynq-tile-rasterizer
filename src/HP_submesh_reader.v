module HP_submesh_reader (
    input wire clk,
    input wire reset,

    // [제어 인터페이스] CPU가 레지스터를 통해 시작 주소를 알려줌
    input wire [31:0] submesh_base_addr, // 서브메쉬가 저장된 DDR3 시작 주소
    input wire        start_read,        // 1 펄스가 들어오면 읽기 시작
    output reg        read_done,         // 1KB(1패킷) 읽기 완료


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


    // [내부 FIFO 연결부] (vtx_stream_fifo 등 뒷단 파이프라인으로 연결)
    output wire [63:0] fifo_wdata,
    output wire        fifo_wvalid,
    input  wire        fifo_wready // vtx_stream_fifo가 꽉 찼으면 0이 됨
);

    // 고정값 설정 (64비트 폭으로 128번 INCR 버스트)
    assign axi_ar_len   = 8'd127; // 0부터 시작하므로 127이 128번을 의미
    assign axi_ar_size  = 3'b011; // 8 Bytes (64 bits)
    assign axi_ar_burst = 2'b01;  // INCR mode

    // 수신 데이터를 FIFO로 바로 바이패스 (필요시 레지스터 한 단 추가)
    assign fifo_wdata  = axi_r_data;
    assign fifo_wvalid = axi_r_valid;
    
    // 핵심!: 파이프라인(FIFO)이 받을 준비가 되어 있어야만 AXI에서도 데이터를 받음
    assign axi_r_ready  = fifo_wready; 

    // 상태 머신 (IDLE -> AR_SEND -> R_WAIT -> DONE) 구현부
    // ...
endmodule