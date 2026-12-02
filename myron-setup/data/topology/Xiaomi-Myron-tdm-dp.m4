# SPDX-License-Identifier: BSD-3-Clause
# Copyright, Linaro Ltd, 2023
#
# Xiaomi POCO F8 Ultra (myron), Kaanapali, speakers on the primary LPAIF TDM
# interface as on stock (TDM-LPAIF-RX-PRIMARY): three TFA9865 in a frame of
# 4 slots of 32 bits, "Left" slot 0, "Right" slot 1, "Bottom" slot 2. The
# endpoint is the LPAIF TDM sink module (module_tdm.m4 overlay, a copy of the
# Audio IF one). For now 2 channels on slots 0-1, as stock plays music on the
# "Left" and "Right" amplifiers only.
#
# + DisplayPort: MultiMedia6 -> DISPLAY_PORT_RX_0 (monitor on the USB-C port),
#   as on the Nubia NX809J; its own stream, so it never takes the speakers'
#   backend.
#
# Build: m4 -I <this dir>/lib -I <linux-msm/audioreach-topology> ...
include(`audioreach/audioreach.m4')
include(`audioreach/stream-subgraph.m4')
include(`audioreach/device-subgraph.m4')
include(`util/route.m4')
include(`util/mixer.m4')
include(`audioreach/tokens.m4')
#
# Stream SubGraphs
#
dnl Playback MultiMedia1: S32_LE only, 16-bit streams play as silence on the
dnl TDM speaker path (the 32-bit ones are fine)
STREAM_SG_PCM_ADD(audioreach/subgraph-stream-vol-playback.m4, FRONTEND_DAI_MULTIMEDIA1,
	`S32_LE', 48000, 48000, 2, 2,
	0x00004001, 0x00004001, 0x00006001, `110000')
dnl Capture MultiMedia3
STREAM_SG_PCM_ADD(audioreach/subgraph-stream-capture.m4, FRONTEND_DAI_MULTIMEDIA3,
	`S16_LE', 48000, 48000, 1, 2,
	0x00004003, 0x00004003, 0x00006020, `110000')
dnl Playback MultiMedia6 (DisplayPort)
STREAM_SG_PCM_ADD(audioreach/subgraph-stream-vol-playback.m4, FRONTEND_DAI_MULTIMEDIA6,
	`S16_LE', 48000, 48000, 2, 2,
	0x0000400b, 0x0000400b, 0x000060a0, `110000')
#
# Device SubGraphs
#
dnl Primary TDM RX 0 (speakers): LPAIF, primary interface, internal sync,
dnl data out enabled, slots 0-1 of 4 x 32 bit, short (bit) sync, normal
dnl polarity, 1 bit clock data delay (the amplifiers' TDMDEL)
DEVICE_AUDIO_IF_SG_ADD(audioreach/subgraph-device-tdm-playback.m4, `Primary TDM0', PRIMARY_TDM_RX_0,
	`S32_LE', 48000, 48000, 2, 2,
	LPAIF_INTF_TYPE_LPAIF, 0, 0, DATA_FORMAT_FIXED_POINT,
	0x00004006, 0x00004006, 0x00006060, `PRIMARY_TDM_RX_0',
	AUDIO_IF_SYNC_SRC_INTERNAL, AUDIO_IF_CTRL_DATA_OE_ENABLE,
	0x3, 4, 32,
	AUDIO_IF_INTF_MODE_TDM, AUDIO_IF_FRAME_SYNC_MODE_SHORT_SYNC,
	0, 1,
	AUDIO_IF_TYPE_QAIF, AUDIO_IF_LANE_MASK_0, 0,
	AUDIO_IF_I_BIT_CLK_EN, AUDIO_IF_INT_CLK_NORMAL,
	AUDIO_IF_EXT_CLK_NORMAL)
dnl
dnl VA Capture (digital microphones, clocked and decimated by the VA macro)
DEVICE_SG_ADD(audioreach/subgraph-device-codec-dma-capture.m4, `VA_CODEC_DMA_TX_0', VA_CODEC_DMA_TX_0,
	`S16_LE', 48000, 48000, 1, 2,
	LPAIF_INTF_TYPE_VA, CODEC_INTF_IDX_TX0, 0, DATA_FORMAT_FIXED_POINT,
	0x00004008, 0x00004008, 0x00006080)
dnl
dnl DisplayPort 0 Playback (USB-C alt mode)
DEVICE_SG_ADD(audioreach/subgraph-device-display-port-playback.m4, `DISPLAY_PORT_RX_0', DISPLAY_PORT_RX_0,
	`S16_LE', 48000, 48000, 2, 2,
	0, 0, 0, DATA_FORMAT_FIXED_POINT,
	0x00004010, 0x00004010, 0x000060b0, `DISPLAY_PORT_RX_0')
dnl

STREAM_DEVICE_PLAYBACK_MIXER(PRIMARY_TDM_RX_0, ``PRIMARY_TDM_RX_0'', ``MultiMedia1'')
STREAM_DEVICE_PLAYBACK_ROUTE(PRIMARY_TDM_RX_0, ``PRIMARY_TDM_RX_0 Audio Mixer'', ``MultiMedia1, stream0.logger1'')

STREAM_DEVICE_CAPTURE_MIXER(FRONTEND_DAI_MULTIMEDIA3, ``VA_CODEC_DMA_TX_0'')
STREAM_DEVICE_CAPTURE_ROUTE(FRONTEND_DAI_MULTIMEDIA3, ``MultiMedia3 Mixer'', ``VA_CODEC_DMA_TX_0, device110.logger1'')

STREAM_DEVICE_PLAYBACK_MIXER(DISPLAY_PORT_RX_0, ``DISPLAY_PORT_RX_0'', ``MultiMedia6'')
STREAM_DEVICE_PLAYBACK_ROUTE(DISPLAY_PORT_RX_0, ``DISPLAY_PORT_RX_0 Audio Mixer'', ``MultiMedia6, stream5.logger1'')
