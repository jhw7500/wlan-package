"""wifi_snmp.m_noise 는 운용 채널의 survey 행만 쓴다(#580).

moal 은 survey 의 모든 행에 noise 를 채우고, 스캔 표에 운용 채널이 없으면 다른 채널 행만 남는다.
그 행으로 대체하면 다른 채널의 noise 를 현재 채널 값처럼 돌려준다.
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import wifi_snmp as ext  # noqa: E402

_ROW_5500 = {"noise": -92, "active_time_ms": 146, "busy_time_ms": 0}
_ROW_5180 = {"noise": -95, "active_time_ms": 50, "busy_time_ms": 50}
_ROW_5240 = {"noise": -96, "active_time_ms": 100, "busy_time_ms": 25}


def test_noise_comes_from_the_operating_channel_row():
    data = {"info": {"freq": 5240}, "channel_info": {"5180": _ROW_5180, "5240": _ROW_5240}}
    assert ext.m_noise(data) == -96


def test_noise_does_not_borrow_the_only_other_channel_row():
    # 보드 실측 꼴: 5240 연결 중 survey 에 5500 한 행만 남고 survey_in_use 가 없다
    data = {"info": {"freq": 5240}, "channel_info": {"5500": _ROW_5500}}
    assert ext.m_noise(data) is None


def test_noise_without_info_freq_uses_survey_in_use():
    data = {"info": {}, "channel_info": {"5180": _ROW_5180, "5240": _ROW_5240},
            "survey_in_use": {"freq": 5240, "active_time_ms": 100, "busy_time_ms": 25, "mono_ms": 1}}
    assert ext.m_noise(data) == -96


def test_noise_without_operating_channel_hint_is_empty():
    data = {"info": {}, "channel_info": {"5500": _ROW_5500}}
    assert ext.m_noise(data) is None
