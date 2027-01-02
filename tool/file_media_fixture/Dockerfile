FROM alpine:3.22
RUN apk add --no-cache samba-server samba-client python3 py3-pip ffmpeg && \
    python3 -m venv /opt/env && /opt/env/bin/pip install --no-cache-dir WsgiDAV==4.3.3 cheroot==10.0.1 && \
    adduser -D fixture && mkdir -p /run/samba /media/data
RUN apk add --no-cache samba-common-tools
ENV PATH=/opt/env/bin:$PATH LANG=C.UTF-8
COPY smb.conf /etc/samba/smb.conf
COPY fixture.py /fixture.py
RUN python /fixture.py generate
ARG HIGH_BITRATE=0
RUN if [ "$HIGH_BITRATE" = 1 ]; then python /fixture.py bandwidth; fi
ENTRYPOINT ["python","/fixture.py"]
