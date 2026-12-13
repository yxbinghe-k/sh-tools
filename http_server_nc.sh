#!/bin/bash

PORT=443

while true; do
  echo -e "🌐 等待连接 on port $PORT..."
  { 
    echo -ne "HTTP/1.1 200 OK\r\n"
    echo -ne "Content-Type: text/html\r\n\r\n"
    echo -ne "<html><body><h1>Hello from Netcat!</h1></body></html>\r\n"
  } | nc -l -p $PORT -q 1
done

