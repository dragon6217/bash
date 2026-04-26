FROM centos:7

# 1. 쉘 스크립트로 레포지토리 주소를 vault(아카이브)로 변경
RUN sed -i 's/mirrorlist/#mirrorlist/g' /etc/yum.repos.d/CentOS-* && \
    sed -i 's|#baseurl=http://mirror.centos.org|baseurl=http://vault.centos.org|g' /etc/yum.repos.d/CentOS-*

# 2. 캐시 정리 및 Vim 설치
RUN yum clean all && \
    yum makecache && \
    yum install -y vim git wget

# 3. 작업 디렉토리 설정
WORKDIR /app

# 기본 실행 명령
CMD ["/bin/bash"]