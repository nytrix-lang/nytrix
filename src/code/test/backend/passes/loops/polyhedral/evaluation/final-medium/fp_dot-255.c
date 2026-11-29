/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[65025],b[65025],c[65025];for(long i=0;i<255;i++)for(long j=0;j<255;j++){a[i*255+j]=(i+j+seed)&15;b[i*255+j]=(i*3+j)&7;c[i*255+j]=0;}for(long i=0;i<255;i++)for(long j=0;j<255;j++)for(long k=0;k<255;k++)c[i*255+j]+=a[i*255+k]*b[j*255+k];long sum=0;for(long i=0;i<255;i++)for(long j=0;j<255;j++)sum+=(long)c[i*255+j]*(i+j+1);return sum;}
