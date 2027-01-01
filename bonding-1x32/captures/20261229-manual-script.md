# 20261229 测试实验记录

## captures\20261229-FPGA-edram-R2W_M
这个目录下面是用示波器同时检测READ和RBL0之后对cell0进行读测试的ADC信号记录

示波器的波形图拍照记录了，观察结果是READ和RBL的信号变化时序没有问题，RBL脉宽61ns，但由于负载的问题导致在500mV上维持的时间不长，只有前1/3个脉宽的时间因为过冲超过了500mV，不知道会不会对读电流有影响。

这个实验里面如果cell 0内的bit一直是1，那么读出的波形是符合预期的。但奇怪的是进行write[0] 0操作之后，cell 0的读出波形依然是向上过冲的，这里比较奇怪。目前在怀疑频率太高了导致写入操作并没有完成，后续进行降频测试。

## captures\20261229-FPGA-edram-300ns-R2W_M
这个目录是将读写脉冲延长到300ns之后的测试记录。示波器观察了read操作中的READ和RBL0这两个信号
![RBL0](./assets/20261229-FPGA-edram-60ns-R_M-RBL0.jpg)
![READ](./assets/20261229-FPGA-edram-60ns-R_M-READ.jpg)

## captures\20261229-FPGA-edram-300ns-W_M
300ns脉冲下观察WRITE信号的目录，观察发现控制信号时序、WBL的电平均没有问题，唯一可能有点偏差的就是WWL的变化，跟WRITE相比的延时比较大，有150ns，但是无伤大雅，脉宽是对的
![](assets/20261229-FPGA-edram-300ns-W_M-WBL0.jpg)
![](assets/20261229-FPGA-edram-300ns-W_M-WBL0-zoom.jpg)
![](assets/20261229-FPGA-edram-300ns-W_M-WWL.jpg)

## captures\20261229-FPGA-edram-1us-W_M
换到1us下重新进行了WRITE信号的观测，跟之前没啥区别，都是正常的，图没有拍

## captures\20261229-FPGA-edram-1us-R2W_ALL
这个目录里面让agent跑了一下所有cell的R2W 1/0两种状态的对比，看看是不是整个阵列都一样。评估之后发现整个阵列都出现了同样的问题，R2W之后不管写的是0还是1读出的waveform几乎完全一致，没有区分度。

目前有两种可能，一个是整个阵列由于某些原因全部坏了。另一种是测试的ADC读出链路有问题。前一种需要用探针台扎针进行测试排除，会破坏目前的bonding，应当为最后一步测试。因此目前需要先进行ADC链路的读出测试，从TIA_OUT信号开始一步步往后查哪里开始ADC的工作不正常了