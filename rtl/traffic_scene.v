`default_nettype none
// Approved 480x370 artwork, RGB332 + semantic lamp masks in M10K ROM.
// The renderer consumes one coherent controller snapshot per video frame.
module traffic_scene (
    input wire clk, reset,
    input wire [9:0] x,y,
    input wire [68:0] status,
    output reg [23:0] rgb
);
    wire [3:0] red, yellow, green, priority_pending;
    wire [1:0] ped, plan, service, ped_pending;
    wire [2:0] phase, stage;
    wire [5:0] countdown;
    wire [7:0] queue_ew,queue_ns,flow_ew,flow_ns;
    wire adaptive;
    assign {red,yellow,green,ped,phase,stage,countdown,plan,service,
        priority_pending,ped_pending,queue_ew,queue_ns,flow_ew,flow_ns,adaptive}=status;
    wire map_area = x < 480 && y >= 55 && y < 425;
    wire panel_area = x >= 480 && x < 640 && y < 480;
    wire [17:0] map_address = (y-10'd55)*18'd480+x;
    wire [16:0] panel_address = y*17'd160+(x-10'd480);
    wire [15:0] artwork;
    wire [7:0] panel_pixel;
`ifdef FPGA_SYNTHESIS
    altsyncram #(.operation_mode("ROM"), .width_a(16), .widthad_a(18),
        .numwords_a(177600), .init_file("assets/intersection.mif"),
        .outdata_reg_a("UNREGISTERED"), .intended_device_family("Cyclone V"),
        .lpm_type("altsyncram")) map_rom (
        .clock0(clk), .clocken0(1'b1), .aclr0(1'b0), .rden_a(1'b1),
        .wren_a(1'b0), .data_a(16'd0),
        .address_a(map_area?map_address:18'd0), .q_a(artwork));
    altsyncram #(.operation_mode("ROM"), .width_a(8), .widthad_a(17),
        .numwords_a(76800), .init_file("assets/panel.mif"),
        .outdata_reg_a("UNREGISTERED"), .intended_device_family("Cyclone V"),
        .lpm_type("altsyncram")) panel_rom (
        .clock0(clk), .clocken0(1'b1), .aclr0(1'b0), .rden_a(1'b1),
        .wren_a(1'b0), .data_a(8'd0),
        .address_a(panel_area?panel_address:17'd0), .q_a(panel_pixel));
`else
    reg [15:0] scene [0:177599];
    reg [7:0] panel [0:76799];
    reg [15:0] artwork_sim;
    reg [7:0] panel_sim;
    assign artwork=artwork_sim;
    assign panel_pixel=panel_sim;
    initial begin
        $readmemh("assets/intersection.hex",scene);
        $readmemh("assets/panel.hex",panel);
    end
    always @(posedge clk) begin
        artwork_sim <= scene[map_area ? map_address : 18'd0];
        panel_sim <= panel[panel_area ? panel_address : 17'd0];
    end
`endif
    // Frame-rate animation; cars stop at lane-centered queue positions on red.
    reg [7:0] motion;
    always @(posedge clk) begin
        if(reset) motion<=0;
        else if(x==0 && y==480) motion<=motion+1'b1;
    end
    function [23:0] expand;
        input [7:0] p;
        begin expand={{p[7:5],p[7:5],p[7:6]},
                      {p[4:2],p[4:2],p[4:3]}, {p[1:0],p[1:0],p[1:0],p[1:0]}}; end
    endfunction
    function [6:0] digit;
        input integer n;
        begin case(n)
          0:digit=7'b1111110;1:digit=7'b0110000;2:digit=7'b1101101;
          3:digit=7'b1111001;4:digit=7'b0110011;5:digit=7'b1011011;
          6:digit=7'b1011111;7:digit=7'b1110000;8:digit=7'b1111111;
          9:digit=7'b1111011;default:digit=0;
        endcase end
    endfunction
    function number_pixel;
        input integer px,py,n;
        reg [6:0] s;
        begin
            s=digit(n);
            number_pixel=(px>=0 && px<12 && py>=0 && py<22) && (
                (s[6] && py<3 && px>=2 && px<10) ||
                (s[5] && px>=9 && py>=2 && py<11) ||
                (s[4] && px>=9 && py>=11 && py<20) ||
                (s[3] && py>=19 && px>=2 && px<10) ||
                (s[2] && px<3 && py>=11 && py<20) ||
                (s[1] && px<3 && py>=2 && py<11) ||
                (s[0] && py>=9 && py<12 && px>=2 && px<10));
        end
    endfunction
    integer tag,head,slot,axis,mask,value,row,local_y;
    integer a,lane,cx,cy,heading,i,j,n,q,along,progress,dx,dy;
    reg active,car,window_pixel;
    always @* begin
        rgb=24'h18252e;
        tag=0;head=0;slot=0;axis=0;mask=0;active=0;
        value=0;row=0;local_y=0;car=0;window_pixel=0;
        a=0;lane=0;cx=0;cy=0;heading=0;i=0;j=0;n=0;q=0;
        along=0;progress=0;dx=0;dy=0;
        if(map_area) begin
            rgb=expand(artwork[7:0]); tag=artwork[12:8];
            if(tag>=1 && tag<=16) begin
                head=(tag-1)/4;slot=(tag-1)%4;
                axis=(head<2)?2:0;mask=3<<axis;
                case(slot)
                  0:active=|(red & mask) && !(|(green & mask)) && !(|(yellow & mask));
                  1:active=|(yellow & mask);
                  2:active=green[axis];
                  3:active=|(green & mask);
                endcase
                rgb=active ? (slot==0?24'hff6666:slot==1?24'hffcc44:24'h55ee99):24'h35464e;
            end else if(tag>=21 && tag<=24) begin
                axis=(tag<23)?2:0;
                rgb=green[axis+1]?24'h55ee99:24'h35464e;
            end else if(tag>=17 && tag<=20) begin
                axis=(tag>=19)?1:0;
                active=tag[0] ? !ped[axis] : ped[axis];
                rgb=active ? (tag[0]?24'hff6666:24'h55ee99):24'h35464e;
            end
            // Four approaches, two lanes each. Moving sprites are illustrative;
            // counts remain the controller's aggregate EW/NS queue estimates.
            for(a=0;a<4;a=a+1) begin
                q=(a<2)?queue_ew:queue_ns;
                for(lane=0;lane<2;lane=lane+1) begin
                    heading=(a<2?0:2)+lane;
                    n=(q>0)?((q>4)?2:1):0;
                    for(i=0;i<2;i=i+1) begin
                        if(i<n) begin
                            along=18+i*23;
                            if(green[heading]) along=along-motion[5:0]*3;
                            case(a)
                              0:begin cx=143-along;cy=lane?200:230;end
                              1:begin cx=337+along;cy=lane?170:140;end
                              2:begin cx=lane?225:195;cy=88-along;end
                              default:begin cx=lane?255:285;cy=282+along;end
                            endcase
                            // After the centre of the intersection, turn into
                            // the outgoing road rather than driving straight.
                            if(lane==1 && along < -90) begin
                                progress=-along-90;
                                case(a)
                                  0:begin cx=233;cy=200-progress;end
                                  1:begin cx=247;cy=170+progress;end
                                  2:begin cx=225+progress;cy=178;end
                                  3:begin cx=255-progress;cy=192;end
                                endcase
                            end
                            dx=$signed({1'b0,x})-cx;dy=$signed({1'b0,y})-55-cy;
                            if((a>=2) != (lane==1 && along < -90)) begin j=dx;dx=dy;dy=j;end
                            if(dx>=-10 && dx<=10 && dy>=-5 && dy<=5) begin
                                car=1;
                                window_pixel=(dx>=-5 && dx<=5 && (dy<=-3 || dy>=3));
                                rgb=window_pixel?24'hc5edf5:(a<2?24'h63bbeb:24'hf5a264);
                            end
                        end
                    end
                end
            end
        end else if(panel_area) begin
            rgb=expand(panel_pixel);
            // Each live number begins beneath its static caption.
            if(y>=90 && y<112) begin value=countdown;row=90;end
            else if(y>=160 && y<182) begin value={5'd0,phase};row=160;end
            else if(y>=220 && y<242) begin value={6'd0,plan};row=220;end
            else if(y>=280 && y<302) begin value=queue_ew;row=280;end
            else if(y>=340 && y<362) begin value=queue_ns;row=340;end
            else if(y>=400 && y<422) begin value={priority_pending,ped_pending};row=400;end
            if(row!=0) begin
                local_y=$signed({1'b0,y})-row;
                if(number_pixel($signed({1'b0,x})-494,local_y,value/100) ||
                   number_pixel($signed({1'b0,x})-510,local_y,(value/10)%10) ||
                   number_pixel($signed({1'b0,x})-526,local_y,value%10)) rgb=24'he5eeed;
            end
        end
        // Compact state strip: active phase, green/yellow/all-red/night stage,
        // priority service and adaptation; legend is documented in README.
        if(y>=440 && y<452 && x<480) begin
            if(x/60==phase) rgb=24'h55ee99;
            else rgb=24'h35464e;
        end
    end
endmodule
`default_nettype wire
