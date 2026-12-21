import { Module } from '@nestjs/common';
import { JwtModule } from '@nestjs/jwt';
import { LiveActivityController } from './live-activity.controller';

@Module({
  imports: [JwtModule.register({})],
  controllers: [LiveActivityController],
})
export class LiveActivityModule {}
